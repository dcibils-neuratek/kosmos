/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * What a USB stick is sent and what it answers, asked the awkward questions on
 * the host.
 *
 * QEMU's stick answers every command at once, in the format it was asked for,
 * and its status is always a valid one. A real stick is not ready at first,
 * reports a unit attention after its reset, may send sense data in the format
 * it prefers, and can lose count. So those are built here a byte at a time.
 * The wrappers are laid out from Bulk-Only 1.0's Tables 5.1 and 5.2; the
 * command blocks and answers from Seagate's SCSI Commands Reference Manual,
 * Rev. J; QEMU's own answers from `hw/scsi/scsi-disk.c`. A stick's GPT
 * header is the Partition Kit's, and `tools/test_partition.c` holds it.
 *
 * Same split as `tools/test_usbdecode.c`, for the same reason.
 */

#include <stdio.h>
#include <string.h>

#include "../user/drivers/usb/storage_decode.h"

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

static int same(const uint8_t *a, const uint8_t *b, unsigned n)
{
    return memcmp(a, b, n) == 0;
}

static void put32le(uint8_t *at, uint32_t value)
{
    at[0] = (uint8_t)value;
    at[1] = (uint8_t)(value >> 8);
    at[2] = (uint8_t)(value >> 16);
    at[3] = (uint8_t)(value >> 24);
}

/* A status wrapper, byte by byte as Table 5.2 lays it out. */
static void csw(uint8_t *b, uint32_t signature, uint32_t tag, uint32_t residue,
                uint8_t status)
{
    put32le(b, signature);
    put32le(b + 4, tag);
    put32le(b + 8, residue);
    b[12] = status;
}

/* INQUIRY for 36 bytes with tag 12345678h, LUN 0, from Table 5.1 by hand. */
static const uint8_t inquiry_cbw[BOT_CBW_LENGTH] = {
    0x55, 0x53, 0x42, 0x43,             /* dCBWSignature, 43425355h */
    0x78, 0x56, 0x34, 0x12,             /* dCBWTag */
    0x24, 0x00, 0x00, 0x00,             /* dCBWDataTransferLength, 36 */
    0x80,                               /* bmCBWFlags: Data-In */
    0x00,                               /* bCBWLUN */
    0x06,                               /* bCBWCBLength */
    0x12, 0x00, 0x00, 0x00, 0x24, 0x00, /* INQUIRY, allocation length 36 */
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
};

int main(void)
{
    uint8_t cdb[16], cbw[BOT_CBW_LENGTH], status[BOT_CSW_LENGTH];
    uint8_t untouched[BOT_CBW_LENGTH];
    struct scsi_capacity cap;
    struct scsi_sense sense;
    uint32_t residue;
    unsigned n, i;
    int all;

    /* ---- the command block wrapper (5.1) ---- */

    n = scsi_inquiry(cdb, 36);
    check(n == 6 && bot_wrap(cbw, 0x12345678u, 36, true, 0, cdb, n)
          && same(cbw, inquiry_cbw, BOT_CBW_LENGTH),
          "INQUIRY's wrapper is not the one Table 5.1 lays out");

    n = scsi_test_unit_ready(cdb);
    check(bot_wrap(cbw, 1, 0, false, 0, cdb, n) && cbw[8] == 0 && cbw[12] == 0
          && cbw[14] == 6,
          "TEST UNIT READY's wrapper does not expect no data, out, six bytes");

    n = scsi_read_10(cdb, 1, 1);
    check(bot_wrap(cbw, 2, 512, true, 3, cdb, n) && cbw[8] == 0x00
          && cbw[9] == 0x02 && cbw[12] == 0x80 && cbw[13] == 3 && cbw[14] == 10
          && same(cbw + 15, cdb, 10),
          "READ (10)'s wrapper does not carry 512 bytes in, LUN 3, and ten "
          "bytes of command");

    memset(cbw, 0xAA, sizeof(cbw));
    memset(untouched, 0xAA, sizeof(untouched));
    check(!bot_wrap(cbw, 3, 0, false, 0, cdb, 0)
          && !bot_wrap(cbw, 3, 0, false, 0, cdb, 17)
          && !bot_wrap(cbw, 3, 0, false, 16, cdb, 6)
          && same(cbw, untouched, BOT_CBW_LENGTH),
          "a command block of 0 or 17 bytes, or LUN 16, was wrapped, or the "
          "wrapper was written anyway");

    /* ---- command blocks ---- */

    n = scsi_test_unit_ready(cdb);
    check(n == 6 && same(cdb, (const uint8_t[6]){ 0 }, 6),
          "TEST UNIT READY is not six zero bytes (Table 202)");

    n = scsi_request_sense(cdb, 18);
    check(n == 6 && same(cdb, (const uint8_t[]){ 0x03, 0, 0, 0, 18, 0 }, 6),
          "REQUEST SENSE for 18 bytes of fixed-format data is not Table 164's");

    n = scsi_inquiry(cdb, 0x0124);
    check(n == 6 && same(cdb, (const uint8_t[]){ 0x12, 0, 0, 0x01, 0x24, 0 }, 6),
          "INQUIRY's allocation length is not bytes 3 and 4, big-endian");

    n = scsi_read_capacity_10(cdb);
    check(n == 10 && cdb[0] == 0x25
          && same(cdb + 1, (const uint8_t[9]){ 0 }, 9),
          "READ CAPACITY (10) is not 25h and nine zero bytes (Table 119)");

    n = scsi_read_10(cdb, 0x12345678u, 0x0102);
    check(n == 10 && same(cdb, (const uint8_t[]){ 0x28, 0, 0x12, 0x34, 0x56,
                                                 0x78, 0, 0x01, 0x02, 0 }, 10),
          "READ (10)'s block address is not bytes 2 to 5 and its length bytes "
          "7 and 8, big-endian (Table 97)");

    n = scsi_write_10(cdb, 0x12345678u, 0x0102);
    check(n == 10 && same(cdb, (const uint8_t[]){ 0x2A, 0, 0x12, 0x34, 0x56,
                                                 0x78, 0, 0x01, 0x02, 0 }, 10),
          "WRITE (10) is not READ (10)'s layout with operation code 2Ah "
          "(Table 216)");

    memset(cdb, 0xAA, sizeof(cdb));
    n = scsi_synchronize_cache_10(cdb);
    check(n == 10 && cdb[0] == 0x35
          && same(cdb + 1, (const uint8_t[9]){ 0 }, 9),
          "SYNCHRONIZE CACHE (10) is not 35h with block 0, a count of 0 - "
          "every block - and IMMED clear (Table 199)");

    /* ---- the command status wrapper (5.2, 6.3) ---- */

    csw(status, 0x53425355u, 7, 0, 0x00);
    check(bot_status_of(status, 13, 7, 36, &residue) == BOT_PASSED
          && residue == 0,
          "QEMU's status for an INQUIRY it answered is not a pass");

    csw(status, 0x53425355u, 7, 28, 0x00);
    check(bot_status_of(status, 13, 7, 36, &residue) == BOT_PASSED
          && residue == 28,
          "a pass with 8 bytes of 36 sent is not a pass with a residue of 28");

    csw(status, 0x53425355u, 7, 8, 0x01);
    check(bot_status_of(status, 13, 7, 8, &residue) == BOT_FAILED,
          "a failed command with nothing sent is not a failure");

    csw(status, 0x53425355u, 7, 0xFFFFFFFFu, 0x02);
    check(bot_status_of(status, 13, 7, 0, &residue) == BOT_PHASE_ERROR,
          "a phase error is meaningful whatever its residue says (6.3.2)");

    csw(status, 0x53425355u, 7, 0, 0x00);
    check(bot_status_of(status, 12, 7, 36, &residue) == BOT_NOT_VALID,
          "twelve bytes were taken for a status wrapper");

    csw(status, 0x43425355u, 7, 0, 0x00);
    check(bot_status_of(status, 13, 7, 36, &residue) == BOT_NOT_VALID,
          "a command wrapper's signature was taken for a status wrapper's");

    csw(status, 0x53425355u, 8, 0, 0x00);
    check(bot_status_of(status, 13, 7, 36, &residue) == BOT_NOT_VALID
          && residue == 0,
          "the status for another command's tag was taken for this one's");

    csw(status, 0x53425355u, 7, 37, 0x00);
    check(bot_status_of(status, 13, 7, 36, &residue) == BOT_NOT_MEANINGFUL,
          "a residue larger than the length asked for was meaningful");

    csw(status, 0x53425355u, 7, 0, 0x03);
    check(bot_status_of(status, 13, 7, 36, &residue) == BOT_NOT_MEANINGFUL,
          "a status of 03h was meaningful");

    /* ---- READ CAPACITY (10) (Table 120) ---- */

    check(scsi_capacity_10((const uint8_t[]){ 0, 0, 0x7f, 0xff, 0, 0, 0x02, 0 },
                           8, &cap)
          && cap.blocks == 32768 && cap.block_size == 512 && !cap.too_many,
          "QEMU's answer for a 16 MB disk is not 32768 blocks of 512 bytes");

    check(scsi_capacity_10((const uint8_t[]){ 0, 0, 0xff, 0xff, 0, 0, 0x10, 0 },
                           8, &cap)
          && cap.blocks == 65536 && cap.block_size == 4096,
          "a disk of 4096-byte blocks is not read as one");

    check(scsi_capacity_10((const uint8_t[]){ 0xff, 0xff, 0xff, 0xfe, 0, 0, 2,
                                              0 }, 8, &cap)
          && cap.blocks == 0xFFFFFFFFull && !cap.too_many,
          "a last block of FFFFFFFEh did not count 4294967295 blocks: the "
          "count was taken in 32 bits");

    check(scsi_capacity_10((const uint8_t[]){ 0xff, 0xff, 0xff, 0xff, 0, 0, 2,
                                              0 }, 8, &cap)
          && cap.too_many && cap.blocks == 0,
          "FFFFFFFFh was not taken for more blocks than READ CAPACITY (10) "
          "counts");

    check(!scsi_capacity_10((const uint8_t[]){ 0, 0, 0x7f, 0xff, 0, 0, 2, 0 },
                            7, &cap),
          "seven bytes of capacity were read as eight");

    check(!scsi_capacity_10((const uint8_t[]){ 0, 0, 0x7f, 0xff, 0, 0, 0, 0 },
                            8, &cap),
          "a block of no bytes was taken");

    /* ---- sense data (Tables 27 and 28) ---- */

    {
        uint8_t fixed[SCSI_SENSE_LENGTH];

        /* QEMU's REQUEST SENSE with nothing to report: fixed, NO SENSE. */
        memset(fixed, 0, sizeof(fixed));
        fixed[0] = 0x70;
        fixed[7] = 10;
        check(scsi_sense(fixed, 18, &sense) && sense.key == 0 && sense.coded
              && sense.asc == 0 && sense.ascq == 0 && !sense.deferred,
              "QEMU's sense with nothing to report is not NO SENSE, 00h/00h");

        /* A unit attention after a reset: 06h, 29h/00h. */
        fixed[2] = 0x06;
        fixed[12] = 0x29;
        check(scsi_sense(fixed, 18, &sense) && sense.key == 6 && sense.coded
              && sense.asc == 0x29 && sense.ascq == 0,
              "a unit attention for a reset is not key 6h, 29h/00h");

        /* VALID set, and the three bits above the key. */
        fixed[0] = 0xF0;
        fixed[2] = 0xE3;
        fixed[12] = 0x11;
        check(scsi_sense(fixed, 18, &sense) && sense.key == 3
              && sense.asc == 0x11,
              "the VALID bit or FILEMARK, EOM and ILI were read into the format "
              "or the key");

        fixed[0] = 0x71;
        check(scsi_sense(fixed, 18, &sense) && sense.deferred,
              "71h is not about an earlier command");

        fixed[0] = 0x70;
        check(scsi_sense(fixed, 13, &sense) && sense.key == 3 && !sense.coded,
              "thirteen bytes of fixed sense were read to byte 13");

        fixed[7] = 5;
        check(scsi_sense(fixed, 18, &sense) && !sense.coded,
              "an additional length of 5 was read as reaching byte 13");

        check(!scsi_sense(fixed, 2, &sense),
              "two bytes of fixed sense were taken as holding a key");

        fixed[0] = 0x00;
        check(!scsi_sense(fixed, 18, &sense),
              "a response code of 00h was taken for sense data");
    }

    check(scsi_sense((const uint8_t[]){ 0x72, 0x02, 0x3a, 0x00, 0, 0, 0, 0 }, 8,
                     &sense)
          && sense.key == 2 && sense.asc == 0x3a && sense.ascq == 0
          && sense.coded && !sense.deferred,
          "descriptor-format NOT READY, medium not present, is not key 2h, "
          "3Ah/00h");

    check(scsi_sense((const uint8_t[]){ 0x73, 0x04, 0x44, 0x00 }, 4, &sense)
          && sense.deferred && sense.key == 4,
          "73h is not a deferred descriptor-format sense");

    check(!scsi_sense((const uint8_t[]){ 0x72, 0x02, 0x3a }, 3, &sense),
          "three bytes of descriptor sense were read to byte 3");

    check(strcmp(scsi_sense_key_name(2), "NOT READY") == 0
          && strcmp(scsi_sense_key_name(6), "UNIT ATTENTION") == 0
          && strcmp(scsi_sense_key_name(15), "COMPLETED") == 0
          && strcmp(scsi_sense_key_name(12), "a reserved sense key") == 0,
          "a sense key's name is not Table 28's");

    /* ---- a command the device does not do (USB step 5e) ---- */

    memset(&sense, 0, sizeof(sense));
    sense.key = 0x5;
    sense.coded = true;
    sense.asc = 0x20;
    check(scsi_not_supported(&sense),
          "ILLEGAL REQUEST, 20h/00h - the ThinkPad's stick's answer to "
          "SYNCHRONIZE CACHE (10) - was not taken as a command it does not do");

    sense.asc = 0x24;
    check(scsi_not_supported(&sense),
          "ILLEGAL REQUEST, 24h/00h - QEMU's stick's, when its flush fails - "
          "was not taken as a command it does not do");

    sense.ascq = 0x02;
    check(!scsi_not_supported(&sense),
          "24h/02h was taken as 24h/00h, where a qualifier names another "
          "condition");

    sense.ascq = 0x00;
    sense.asc = 0x21;
    check(!scsi_not_supported(&sense),
          "ILLEGAL REQUEST, 21h/00h - a block out of range, which the next "
          "request need not repeat - was taken as a command the stick does "
          "not do");

    sense.asc = 0x20;
    sense.key = 0x2;
    check(!scsi_not_supported(&sense),
          "NOT READY with 20h/00h was taken as a command the stick does not do");

    sense.key = 0x5;
    sense.coded = false;
    check(!scsi_not_supported(&sense),
          "ILLEGAL REQUEST with no additional sense code sent was taken as a "
          "command the stick does not do");

    /* CRC-32 and a GPT header were read here; they are the Partition
     * Kit's now, and `tools/test_partition.c` holds them. */

    all = 1;

    for (i = 0; i < 16; i++) {
        all = all && scsi_sense_key_name(i) != NULL;
    }

    check(all && scsi_sense_key_name(0x1F) == scsi_sense_key_name(0x0F),
          "a sense key's name is missing, or a key past Fh is not its low "
          "four bits");

    if (fails == 0) {
        printf("PASS: %d checks on what a stick is sent and answers (Bulk-Only "
               "wrappers, SCSI command blocks, capacity, sense in both formats, "
               "and a command the stick does not do).\n", checks);
        return 0;
    }

    printf("FAIL: %d of %d checks on what a stick is sent and answers.\n",
           fails, checks + fails);
    return 1;
}
