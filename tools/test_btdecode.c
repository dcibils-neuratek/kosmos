/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A Bluetooth adapter's bytes, decoded on the host (`bluetooth.md` B1).
 *
 * QEMU has no Bluetooth adapter, so what `xhci.c` reads of one in a machine
 * comes from a real one, and until one is plugged in these are the bytes:
 *
 *   - **a configuration** in the layout the Core specification gives
 *     (Volume 4 Part B 2.1), which a CSR8510 and a Realtek RTL8761B both
 *     have: interface 0 with an interrupt IN of 16 bytes and two bulk
 *     endpoints of 64, interface 1's voice settings after it. Composed from
 *     the specification, not printed from a device; the first adapter's own
 *     bytes go in beside it;
 *   - **the answers** to HCI Reset and the three reads, composed from
 *     Volume 4 Part E 7.4 for a CSR8510: Bluetooth 4.0, company 10;
 *   - **events cut** into 16-byte packets as an interrupt endpoint hands
 *     them over, two in one packet, and Read Local Name's 254 bytes across
 *     sixteen.
 *
 * And what no adapter sends: every length of the configuration cut short
 * before a page that is not mapped, a descriptor of length zero, an HCI
 * interface missing an endpoint, setting 1 before setting 0, a second
 * adapter's interface after the first, and answers to the wrong command,
 * with a failed status, or shorter than their parameters.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include "../user/drivers/usb/btusb_decode.h"
#include "../user/drivers/bluetooth/hci_decode.h"
#include "../user/drivers/bluetooth/btsim.h"
#include "../user/drivers/bluetooth/gap_decode.h"
#include "../user/drivers/bluetooth/intelfw.h"
#include "../user/include/hciring.h"

static int checks;
static int fails;

static void check(int ok, const char *what)
{
    if (ok) {
        checks++;
    } else {
        fails++;
        printf("  not ok: %s\n", what);
    }
}

/* An adapter's configuration, as Volume 4 Part B 2.1 lays it out. */
static const uint8_t ADAPTER[] = {
    9, 0x02, 0x4F, 0, 2, 1, 0, 0xE0, 50,            /* configuration 1, 2 ifs */
    9, 0x04, 0, 0, 3, 0xE0, 0x01, 0x01, 0,          /* HCI, 3 endpoints */
    7, 0x05, 0x81, 0x03, 0x10, 0x00, 1,             /* EP 1 IN, interrupt, 16 */
    7, 0x05, 0x02, 0x02, 0x40, 0x00, 1,             /* EP 2 OUT, bulk, 64 */
    7, 0x05, 0x82, 0x02, 0x40, 0x00, 1,             /* EP 2 IN, bulk, 64 */
    9, 0x04, 1, 0, 2, 0xE0, 0x01, 0x01, 0,          /* voice, setting 0 */
    7, 0x05, 0x03, 0x01, 0x00, 0x00, 1,             /* EP 3 OUT, iso, 0 */
    7, 0x05, 0x83, 0x01, 0x00, 0x00, 1,             /* EP 3 IN, iso, 0 */
    9, 0x04, 1, 1, 2, 0xE0, 0x01, 0x01, 0,          /* voice, setting 1 */
    7, 0x05, 0x03, 0x01, 0x09, 0x00, 1,             /* EP 3 OUT, iso, 9 */
    7, 0x05, 0x83, 0x01, 0x09, 0x00, 1,             /* EP 3 IN, iso, 9 */
};

static void test_adapter(void)
{
    struct usb_bluetooth b;

    btusb_decode_config(ADAPTER, sizeof ADAPTER, 0, &b);
    check(b.ok, "the adapter: read");
    check(!b.malformed, "the adapter: not malformed");
    check(b.configuration == 1, "the adapter: configuration 1");
    check(b.interface == 0, "the adapter: interface 0");
    check(b.event_endpoint == 1 && b.event_packet == 16
          && b.event_interval == 1, "the adapter: events on EP 1, 16 bytes");
    check(b.acl_in == 2 && b.acl_in_packet == 64, "the adapter: ACL in on EP 2");
    check(b.acl_out == 2 && b.acl_out_packet == 64,
          "the adapter: ACL out on EP 2");
}

/* Interface 1's isochronous endpoints are never taken for interface 0's. */
static void test_voice_ignored(void)
{
    uint8_t c[sizeof ADAPTER];
    struct usb_bluetooth b;

    memcpy(c, ADAPTER, sizeof c);
    c[9 + 4] = 2;                                   /* it claims two endpoints */
    memmove(c + 25, c + 32, sizeof c - 32);         /* and the bulk OUT goes */
    btusb_decode_config(c, sizeof c - 7, 0, &b);
    check(!b.ok, "no bulk OUT: not read");
    check(b.acl_out == 0, "no bulk OUT: interface 1's iso OUT is not taken");
}

/* Every length short of the whole, against a page that is not there. */
static void test_cut_short(void)
{
    long page = sysconf(_SC_PAGESIZE);
    uint8_t *two = mmap(0, 2 * (size_t)page, PROT_READ | PROT_WRITE,
                        MAP_PRIVATE | MAP_ANON, -1, 0);
    unsigned n, bad = 0;

    if (two == MAP_FAILED || mprotect(two + page, (size_t)page, PROT_NONE)) {
        check(0, "cut short: the guard page");
        return;
    }

    for (n = 0; n < sizeof ADAPTER; n++) {
        uint8_t *at = two + page - n;
        struct usb_bluetooth b;

        memcpy(at, ADAPTER, n);
        btusb_decode_config(at, n, 0, &b);

        /* A cut inside a descriptor is malformed and refuses the whole,
         * the voice's included; on a boundary, read once the bulk IN is. */
        bool boundary = false;
        for (unsigned at = 0; at <= n; at += ADAPTER[at]) {
            if (at == n) { boundary = true; break; }
        }
        if (b.malformed != !boundary || b.ok != (boundary && n >= 39)) bad++;
    }

    check(bad == 0, "cut short: read exactly when whole to its endpoints");
    munmap(two, 2 * (size_t)page);
}

static void test_malformed(void)
{
    static const uint8_t zero[] = { 9, 0x02, 0x12, 0, 1, 1, 0, 0xE0, 50,
                                    0, 0x04, 0, 0, 3, 0xE0, 1, 1, 0 };
    static const uint8_t over[] = { 9, 0x02, 0x12, 0, 1, 1, 0, 0xE0, 50,
                                    40, 0x04, 0, 0, 3, 0xE0, 1, 1, 0 };
    struct usb_bluetooth b;

    btusb_decode_config(zero, sizeof zero, 0, &b);
    check(b.malformed && !b.ok, "a descriptor of length zero: malformed");
    btusb_decode_config(over, sizeof over, 0, &b);
    check(b.malformed && !b.ok, "a length past the end: malformed");
}

/* Not Bluetooth: a Wi-Fi adapter, vendor-specific, with the same endpoints. */
static void test_not_bluetooth(void)
{
    uint8_t c[sizeof ADAPTER];
    struct usb_bluetooth b;

    memcpy(c, ADAPTER, sizeof c);
    c[9 + 5] = 0xFF;
    c[9 + 6] = 0xFF;
    c[9 + 7] = 0xFF;
    c[50 + 5] = c[66 + 5] = 0xFF;
    btusb_decode_config(c, sizeof c, 0, &b);
    check(!b.ok && b.event_endpoint == 0, "vendor-specific: not read");

    /* Apple's and Broadcom's form (`btusb.c`'s vendor-and-interface
     * entries): FFh, subclass 1, protocol 1, from those two vendors only. */
    memcpy(c, ADAPTER, sizeof c);
    c[9 + 5] = 0xFF;
    btusb_decode_config(c, sizeof c, 0x05AC, &b);
    check(b.ok && b.event_endpoint == 1 && b.acl_in == 2 && b.acl_out == 2,
          "vendor-specific: Apple's FF/01/01 is Bluetooth");
    btusb_decode_config(c, sizeof c, 0x0A5C, &b);
    check(b.ok, "vendor-specific: Broadcom's FF/01/01 is Bluetooth");
    btusb_decode_config(c, sizeof c, 0x8087, &b);
    check(!b.ok, "vendor-specific: another vendor's FF/01/01 is not");
    c[9 + 6] = 0xFF;
    btusb_decode_config(c, sizeof c, 0x05AC, &b);
    check(!b.ok, "vendor-specific: Apple's FF/FF/01 is not");
}

/* Setting 1 of an HCI interface first: only setting 0 is the one. */
static void test_setting_one_first(void)
{
    static const uint8_t c[] = {
        9, 0x02, 0x3B, 0, 1, 1, 0, 0xE0, 50,
        9, 0x04, 0, 1, 3, 0xE0, 0x01, 0x01, 0,      /* setting 1 */
        7, 0x05, 0x84, 0x03, 0x20, 0x00, 1,
        7, 0x05, 0x05, 0x02, 0x40, 0x00, 1,
        7, 0x05, 0x85, 0x02, 0x40, 0x00, 1,
        9, 0x04, 0, 0, 3, 0xE0, 0x01, 0x01, 0,      /* setting 0 */
        7, 0x05, 0x81, 0x03, 0x10, 0x00, 1,
        7, 0x05, 0x02, 0x02, 0x40, 0x00, 1,
        7, 0x05, 0x82, 0x02, 0x40, 0x00, 1,
    };
    struct usb_bluetooth b;

    btusb_decode_config(c, sizeof c, 0, &b);
    check(b.ok && b.event_endpoint == 1 && b.acl_in == 2 && b.acl_out == 2,
          "setting 1 first: setting 0's endpoints");
}

/* Two radios: the second interface's endpoints are not the first's. */
static void test_two_radios(void)
{
    static const uint8_t c[] = {
        9, 0x02, 0x3B, 0, 2, 1, 0, 0xE0, 50,
        9, 0x04, 0, 0, 2, 0xE0, 0x01, 0x01, 0,      /* no bulk OUT */
        7, 0x05, 0x81, 0x03, 0x10, 0x00, 1,
        7, 0x05, 0x82, 0x02, 0x40, 0x00, 1,
        9, 0x04, 1, 0, 3, 0xE0, 0x01, 0x01, 0,      /* a second radio */
        7, 0x05, 0x83, 0x03, 0x10, 0x00, 1,
        7, 0x05, 0x04, 0x02, 0x40, 0x00, 1,
        7, 0x05, 0x84, 0x02, 0x40, 0x00, 1,
    };
    struct usb_bluetooth b;

    btusb_decode_config(c, sizeof c, 0, &b);
    check(!b.ok && b.acl_out == 0, "two radios: the second is not mixed in");
}

/* ---- HCI ---------------------------------------------------------------- */

static void test_commands(void)
{
    uint8_t out[300], params[256];
    unsigned n;

    n = hci_command(out, sizeof out, HCI_RESET, 0, 0);
    check(n == 3 && out[0] == 0x03 && out[1] == 0x0C && out[2] == 0,
          "Reset: 03 0C 00");
    n = hci_command(out, sizeof out, HCI_READ_BD_ADDR, 0, 0);
    check(n == 3 && out[0] == 0x09 && out[1] == 0x10, "Read BD_ADDR: 09 10 00");

    memset(params, 0xA5, sizeof params);
    n = hci_command(out, sizeof out, 0x0C13, params, 248);  /* Write Local Name */
    check(n == 251 && out[2] == 248 && out[250] == 0xA5,
          "Write Local Name: 248 parameter bytes");
    check(hci_command(out, sizeof out, 0x0C13, params, 256) == 0,
          "256 parameter bytes: refused");
    check(hci_command(out, 250, 0x0C13, params, 248) == 0,
          "too little room: refused");
    check(hci_command(out, 3, HCI_RESET, 0, 0) == 3, "exactly room: built");
}

/* The four answers, as a CSR8510 gives them. */
static const uint8_t RESET_DONE[] = { 0x0E, 4, 1, 0x03, 0x0C, 0x00 };
static const uint8_t VERSION_DONE[] = {
    0x0E, 12, 1, 0x01, 0x10, 0x00,
    6, 0xBB, 0x22, 6, 0x0A, 0x00, 0xBB, 0x22,
};
static const uint8_t ADDRESS_DONE[] = {
    0x0E, 10, 1, 0x09, 0x10, 0x00, 0x13, 0x71, 0xDA, 0x7D, 0x1A, 0x00,
};
static const uint8_t FEATURES_DONE[] = {
    0x0E, 12, 1, 0x03, 0x10, 0x00,
    0xFF, 0xFE, 0x8F, 0xFE, 0xD8, 0x3F, 0x5B, 0x87,
};

static bool answer_of(const uint8_t *bytes, unsigned length,
                      struct hci_answer *a)
{
    struct hci_event e;

    return hci_decode_event(bytes, length, &e) && hci_decode_answer(&e, a);
}

static void test_answers(void)
{
    struct hci_answer a;
    struct hci_version v;
    uint8_t address[6], features[8];
    char text[18];

    check(answer_of(RESET_DONE, sizeof RESET_DONE, &a) && a.complete
          && a.opcode == HCI_RESET && a.status == 0 && a.commands == 1
          && a.ret_length == 0, "Reset: complete, success");

    check(answer_of(VERSION_DONE, sizeof VERSION_DONE, &a)
          && hci_decode_version(&a, &v), "Read Local Version: read");
    check(v.hci_version == 6 && v.hci_subversion == 0x22BB
          && v.lmp_version == 6 && v.manufacturer == 10
          && v.lmp_subversion == 0x22BB, "Read Local Version: each field");
    check(strcmp(hci_version_name(v.hci_version), "4.0") == 0, "version 6: 4.0");
    check(strcmp(hci_manufacturer_name(v.manufacturer), "Qualcomm (CSR)") == 0,
          "company 10: Qualcomm (CSR)");
    check(strcmp(hci_manufacturer_name(93), "Realtek") == 0, "93: Realtek");
    check(hci_manufacturer_name(9999) == 0, "an unknown company: none");
    check(strcmp(hci_version_name(14), "6.0") == 0 && hci_version_name(15) == 0,
          "versions: 6.0 the last known");

    check(answer_of(ADDRESS_DONE, sizeof ADDRESS_DONE, &a)
          && hci_decode_address(&a, address), "Read BD_ADDR: read");
    hci_format_address(address, text);
    check(strcmp(text, "00:1A:7D:DA:71:13") == 0,
          "the address: most significant first");

    check(answer_of(FEATURES_DONE, sizeof FEATURES_DONE, &a)
          && hci_decode_features(&a, features), "Read Local Features: read");
    check(hci_feature(features, HCI_FEATURE_LE), "features: LE");
    check(!hci_feature(features, HCI_FEATURE_BREDR_NOT_SUPPORTED),
          "features: BR/EDR supported");
    check(hci_feature(features, HCI_FEATURE_SSP), "features: SSP");
    check(hci_feature(features, 0) && !hci_feature(features, 64),
          "features: bit 0, and none past 63");

    /* The wrong command's answer is not taken for this one's. */
    check(answer_of(VERSION_DONE, sizeof VERSION_DONE, &a)
          && !hci_decode_address(&a, address), "version's answer: no address");
}

static void test_bad_answers(void)
{
    static const uint8_t failed[] = {
        0x0E, 12, 1, 0x01, 0x10, 0x01, 6, 0, 0, 6, 0x0A, 0, 0, 0,
    };
    static const uint8_t short_version[] = {
        0x0E, 11, 1, 0x01, 0x10, 0x00, 6, 0, 0, 6, 0x0A, 0, 0,
    };
    static const uint8_t pending[] = { 0x0F, 4, 0x00, 1, 0x05, 0x04 };
    static const uint8_t only_count[] = { 0x0E, 3, 1, 0x00, 0x00 };
    static const uint8_t other[] = { 0x05, 4, 0, 0x40, 0x00, 0x13 };
    struct hci_answer a;
    struct hci_version v;
    struct hci_event e;

    check(answer_of(failed, sizeof failed, &a) && a.status == 1
          && !hci_decode_version(&a, &v), "a failed status: not read");
    check(answer_of(short_version, sizeof short_version, &a)
          && !hci_decode_version(&a, &v), "seven bytes of eight: not read");
    check(answer_of(pending, sizeof pending, &a) && !a.complete
          && a.opcode == 0x0405 && a.status == 0 && a.commands == 1,
          "Command Status: Create Connection pending");
    check(answer_of(only_count, sizeof only_count, &a) && a.opcode == 0
          && a.ret == 0, "Command Complete with opcode 0: a count only");
    check(hci_decode_event(other, sizeof other, &e)
          && !hci_decode_answer(&e, &a), "Disconnection Complete: no answer");
    check(!hci_decode_event(VERSION_DONE, sizeof VERSION_DONE - 1, &e),
          "an event a byte short: refused");
    check(!hci_decode_event(VERSION_DONE, 1, &e), "one byte: refused");
}

/* Bytes handed over `size` at a time, as an endpoint of that packet size
 * would; every whole event copied to `out`, and how many there were. */
static unsigned assemble(const uint8_t *in, unsigned length, unsigned size,
                         uint8_t out[][HCI_EVENT_MAX], unsigned *lengths)
{
    struct hci_assembler a = { .have = 0 };
    unsigned at = 0, events = 0;

    while (at < length) {
        unsigned packet = length - at < size ? length - at : size;
        unsigned off = 0;

        while (off < packet) {
            unsigned used;

            if (hci_assemble(&a, in + at + off, packet - off, &used)) {
                /* More than the stream holds is an assembler that does
                 * not let go: a failure, not an overrun. */
                if (events == 8) return 99;
                memcpy(out[events], a.bytes, a.have);
                lengths[events++] = a.have;
            }
            if (used == 0) return 99;           /* it would never finish */
            off += used;
        }
        at += packet;
    }
    return events;
}

static void test_assembly(void)
{
    static uint8_t out[8][HCI_EVENT_MAX];
    unsigned lengths[8];
    uint8_t stream[600];
    unsigned n = 0, events, size;
    bool all = true;

    /* Read Local Name's answer: 254 bytes, sixteen packets of 16. */
    stream[n++] = 0x0E;
    stream[n++] = 252;
    stream[n++] = 1;
    stream[n++] = 0x14;
    stream[n++] = 0x0C;
    stream[n++] = 0x00;
    memset(stream + n, 'k', 248);
    n += 248;

    /* Then two events, one starting inside the last packet of the name. */
    memcpy(stream + n, RESET_DONE, sizeof RESET_DONE);
    n += sizeof RESET_DONE;
    memcpy(stream + n, VERSION_DONE, sizeof VERSION_DONE);
    n += sizeof VERSION_DONE;

    events = assemble(stream, n, 16, out, lengths);
    check(events == 3, "16-byte packets: three events");
    check(lengths[0] == 254 && out[0][253] == 'k' && out[0][1] == 252,
          "the name's answer: whole across sixteen packets");
    check(lengths[1] == sizeof RESET_DONE
          && memcmp(out[1], RESET_DONE, sizeof RESET_DONE) == 0,
          "Reset's answer: from the name's last packet");
    check(lengths[2] == sizeof VERSION_DONE
          && memcmp(out[2], VERSION_DONE, sizeof VERSION_DONE) == 0,
          "the version: whole after it");

    /* Every packet size from one byte to all of it, the same three events. */
    for (size = 1; size <= n; size++) {
        if (assemble(stream, n, size, out, lengths) != 3
            || lengths[0] != 254 || lengths[1] != sizeof RESET_DONE
            || memcmp(out[2], VERSION_DONE, sizeof VERSION_DONE) != 0) {
            all = false;
        }
    }
    check(all, "every packet size: the same three events");

    /* An event with no parameters is whole at its header. */
    {
        static const uint8_t empty[] = { 0x10, 0 };     /* Hardware Error, 0 */
        struct hci_assembler a = { .have = 0 };
        unsigned used;

        check(hci_assemble(&a, empty, 2, &used) && used == 2 && a.have == 2,
              "no parameters: whole at its header");
    }
}

/* Intel Read Version in its fixed form, composed from Linux's `struct
 * intel_version`: platform 37h, hardware variant 13h revision 03h, in its
 * bootloader (06h), built in week 30 of 2018. Not a chip's own bytes; the
 * T14's go beside these when it has said them. */
static const uint8_t INTEL_DONE[] = {
    0x0E, 13, 1, 0x05, 0xFC, 0x00,
    0x37, 0x13, 0x03, 0x06, 0x10, 0x00, 30, 18, 0x00,
};

static void test_intel(void)
{
    static const uint8_t longer[] = {
        0x0E, 14, 1, 0x05, 0xFC, 0x00,
        0x37, 0x13, 0x03, 0x06, 0x10, 0x00, 30, 18, 0x00, 0x00,
    };
    static const uint8_t failed[] = {
        0x0E, 13, 1, 0x05, 0xFC, 0x01,
        0x37, 0x13, 0x03, 0x06, 0x10, 0x00, 30, 18, 0x00,
    };
    struct hci_intel_version v;
    struct hci_answer a;

    check(answer_of(INTEL_DONE, sizeof INTEL_DONE, &a)
          && a.opcode == HCI_INTEL_READ_VERSION
          && hci_decode_intel_version(&a, &v), "Intel Read Version: read");
    check(v.hw_platform == 0x37 && v.hw_variant == 0x13 && v.hw_revision == 3
          && v.fw_variant == HCI_INTEL_BOOTLOADER && v.fw_build_ww == 30
          && v.fw_build_yy == 18, "Intel Read Version: each field");
    check(answer_of(longer, sizeof longer, &a)
          && !hci_decode_intel_version(&a, &v),
          "Intel Read Version: a longer answer is not the fixed form");
    check(answer_of(failed, sizeof failed, &a)
          && !hci_decode_intel_version(&a, &v),
          "Intel Read Version: a failed status is not read");
}

/* ---- btsim ---------------------------------------------------------- */

/* A command as the stack puts it in the ring: its type, then the packet. */
static unsigned ring_command(uint8_t *out, uint16_t opcode)
{
    out[0] = HCI_PACKET_COMMAND;
    return 1u + hci_command(out + 1, 300, opcode, 0, 0);
}

/* The simulator's next packet, read as the stack reads it. */
static bool sim_answer(struct btsim *s, struct hci_answer *a, uint8_t *keep)
{
    unsigned n = btsim_next(s, keep, BTSIM_PACKET_MAX);
    struct hci_event e;

    return n > 1 && keep[0] == HCI_PACKET_EVENT
        && hci_decode_event(keep + 1, n - 1, &e) && hci_decode_answer(&e, a);
}

static void test_btsim(void)
{
    static struct btsim s;
    uint8_t packet[300], keep[BTSIM_PACKET_MAX];
    struct hci_answer a;
    struct hci_version v;
    struct hci_buffers b;
    uint8_t address[6], features[8];
    char text[18];
    unsigned i;

    btsim_start(&s);
    check(btsim_next(&s, keep, sizeof keep) == 0, "btsim: silent until asked");

    btsim_take(&s, packet, ring_command(packet, HCI_RESET));
    check(sim_answer(&s, &a, keep) && a.opcode == HCI_RESET && a.status == 0
          && s.reset, "btsim: Reset answered");

    /* The setup the stack sends, in its order, each answer read back by the
     * decoders the stack uses. */
    btsim_take(&s, packet, ring_command(packet, HCI_READ_LOCAL_VERSION));
    btsim_take(&s, packet, ring_command(packet, HCI_READ_BD_ADDR));
    btsim_take(&s, packet, ring_command(packet, HCI_READ_LOCAL_FEATURES));
    btsim_take(&s, packet, ring_command(packet, HCI_READ_BUFFER_SIZE));

    check(sim_answer(&s, &a, keep) && hci_decode_version(&a, &v)
          && v.hci_version == BTSIM_VERSION && v.manufacturer == BTSIM_COMPANY,
          "btsim: Bluetooth 5.1, the testing company");
    check(strcmp(hci_version_name(v.hci_version), "5.1") == 0
          && hci_manufacturer_name(v.manufacturer) != 0,
          "btsim: its version and company have names");
    check(sim_answer(&s, &a, keep) && hci_decode_address(&a, address),
          "btsim: an address");
    hci_format_address(address, text);
    check(strcmp(text, "02:4B:4F:53:4D:4F") == 0,
          "btsim: 02:4B:4F:53:4D:4F, locally administered");
    check(sim_answer(&s, &a, keep) && hci_decode_features(&a, features)
          && hci_feature(features, HCI_FEATURE_LE)
          && hci_feature(features, HCI_FEATURE_SSP)
          && !hci_feature(features, HCI_FEATURE_BREDR_NOT_SUPPORTED),
          "btsim: Classic and LE, with SSP");
    check(sim_answer(&s, &a, keep) && hci_decode_buffers(&a, &b)
          && b.acl_length == BTSIM_ACL_LENGTH && b.acl_packets == BTSIM_ACL_PACKETS,
          "btsim: 8 ACL buffers of 1021 bytes");
    check(btsim_next(&s, keep, sizeof keep) == 0, "btsim: each answered once");

    /* What it does not know, it says so as a controller does. */
    btsim_take(&s, packet, ring_command(packet, 0x0C13));
    check(sim_answer(&s, &a, keep) && a.complete && a.opcode == 0x0C13
          && a.status == 0x01, "btsim: Unknown HCI Command for the rest");

    /* What is not a whole command is dropped, as a controller drops it. */
    i = ring_command(packet, HCI_RESET);
    btsim_take(&s, packet, i - 1u);
    packet[0] = HCI_PACKET_ACL;
    btsim_take(&s, packet, i);
    btsim_take(&s, packet, 0);
    check(btsim_next(&s, keep, sizeof keep) == 0 && s.commands == 6,
          "btsim: short packets and non-commands ignored");

    /* More than it holds: the rest counted, never written past the queue. */
    for (i = 0; i < BTSIM_QUEUE + 3u; i++) {
        btsim_take(&s, packet, ring_command(packet, HCI_READ_BD_ADDR));
    }
    check(s.count == BTSIM_QUEUE && s.dropped == 3,
          "btsim: a full queue counts what it drops");

    /* A Reset ends what was waiting, and is answered alone. */
    btsim_take(&s, packet, ring_command(packet, HCI_RESET));
    check(s.count == 1 && sim_answer(&s, &a, keep) && a.opcode == HCI_RESET,
          "btsim: Reset clears what was waiting");
}

/* ---- what is nearby ------------------------------------------------ */

struct seen {
    struct gap_found f[8];
    unsigned n;
};

static void keep(void *ctx, const struct gap_found *f)
{
    struct seen *s = ctx;

    if (s->n < 8) {
        s->f[s->n++] = *f;
    }
}

/* A command with parameters, as the stack puts it in the ring. */
static unsigned ring_command_with(uint8_t *out, uint16_t opcode,
                                  const uint8_t *params, unsigned length)
{
    out[0] = HCI_PACKET_COMMAND;
    return 1u + hci_command(out + 1, 300, opcode, params, length);
}

/* The simulator's next event, decoded. */
static bool sim_event(struct btsim *s, uint8_t *keep_bytes, struct hci_event *e)
{
    unsigned n = btsim_next(s, keep_bytes, BTSIM_PACKET_MAX);

    return n > 1 && keep_bytes[0] == HCI_PACKET_EVENT
        && hci_decode_event(keep_bytes + 1, n - 1, e);
}

static void test_nearby(void)
{
    static struct btsim s;
    static const uint8_t inquiry[5] = { 0x33, 0x8B, 0x9E, 4, 0 };
    static const uint8_t on[2] = { 1, 1 }, off[2] = { 0, 0 };
    uint8_t packet[300], bytes[BTSIM_PACKET_MAX], address[6];
    uint8_t name_request[10];
    char name[GAP_NAME_BYTES], text[18];
    struct hci_answer a;
    struct hci_event e;
    struct seen seen = { .n = 0 };
    uint8_t status = 0xFF;

    btsim_start(&s);

    /* Before the event mask is set, a controller keeps Extended Inquiry
     * Result (bit 46) to itself, as the default mask leaves it out. */
    btsim_take(&s, packet, ring_command_with(packet, 0x0401, inquiry, 5));
    check(sim_event(&s, bytes, &e) && hci_decode_answer(&e, &a)
          && sim_event(&s, bytes, &e) && gap_decode_inquiry_complete(&e, &status)
          && btsim_next(&s, bytes, sizeof bytes) == 0 && s.masked == 3,
          "inquiry: the default mask keeps every result back");

    /* The mask the stack sets (`bluetooth.c`, configure): the default,
     * Extended Inquiry Result, Secure Simple Pairing's events, LE Meta. */
    {
        static const uint8_t mask[8] = {
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x5F, 0x3F, 0x2C,
        };

        btsim_take(&s, packet, ring_command_with(packet, 0x0C01, mask, 8));
        check(sim_event(&s, bytes, &e) && hci_decode_answer(&e, &a)
              && a.opcode == 0x0C01 && a.status == 0, "event mask: set");
    }
    s.inquiries = 0;

    /* An inquiry: taken, the three Classic neighbours, complete. */
    btsim_take(&s, packet, ring_command_with(packet, 0x0401, inquiry, 5));
    check(sim_event(&s, bytes, &e) && hci_decode_answer(&e, &a) && !a.complete
          && a.opcode == 0x0401 && a.status == 0, "inquiry: taken, by Command Status");
    check(sim_event(&s, bytes, &e) && gap_decode_inquiry(&e, keep, &seen) == 1
          && sim_event(&s, bytes, &e) && gap_decode_inquiry(&e, keep, &seen) == 1
          && sim_event(&s, bytes, &e) && gap_decode_inquiry(&e, keep, &seen) == 1,
          "inquiry: three Extended Inquiry Results");
    check(sim_event(&s, bytes, &e) && gap_decode_inquiry_complete(&e, &status)
          && status == 0, "inquiry: complete");
    check(seen.n == 3 && strcmp(seen.f[0].name, "Keyboard K380") == 0
          && seen.f[0].name_complete && seen.f[0].has_rssi && seen.f[0].rssi == -48
          && seen.f[0].transport == GAP_CLASSIC
          && gap_kind(&seen.f[0]) == GAP_KIND_KEYBOARD,
          "inquiry: the K380, a keyboard, named in its EIR");
    hci_format_address(seen.f[0].address, text);
    check(strcmp(text, "02:4B:53:00:03:80") == 0, "inquiry: the K380's address");
    check(strcmp(seen.f[1].name, "Mouse M557") == 0 && seen.f[1].rssi == -55
          && gap_kind(&seen.f[1]) == GAP_KIND_MOUSE,
          "inquiry: the M557, a mouse, named in its EIR");
    check(seen.f[2].name[0] == 0 && gap_kind(&seen.f[2]) == GAP_KIND_HEADPHONES
          && seen.f[2].rssi == -71, "inquiry: headphones, with no name yet");

    /* Their name, asked: Page_Scan_Repetition_Mode R1, reserved, offset. */
    memcpy(name_request, seen.f[2].address, 6);
    name_request[6] = 1;
    name_request[7] = 0;
    name_request[8] = name_request[9] = 0;
    btsim_take(&s, packet, ring_command_with(packet, 0x0419, name_request, 10));
    check(sim_event(&s, bytes, &e) && hci_decode_answer(&e, &a) && !a.complete
          && a.opcode == 0x0419, "remote name: taken");
    check(sim_event(&s, bytes, &e) && gap_decode_remote_name(&e, address, name)
          && memcmp(address, seen.f[2].address, 6) == 0
          && strcmp(name, "Pixel Buds") == 0, "remote name: Pixel Buds");

    /* Someone who is not there: Page Timeout, and no name read. */
    name_request[0] ^= 0xFF;
    btsim_take(&s, packet, ring_command_with(packet, 0x0419, name_request, 10));
    check(sim_event(&s, bytes, &e) && sim_event(&s, bytes, &e)
          && e.code == HCI_EVENT_REMOTE_NAME
          && !gap_decode_remote_name(&e, address, name),
          "remote name: nobody there, Page Timeout");

    /* A Low Energy scan: on, then the mouse. */
    seen.n = 0;
    btsim_take(&s, packet, ring_command_with(packet, 0x200C, on, 2));
    check(sim_event(&s, bytes, &e) && hci_decode_answer(&e, &a) && a.complete
          && a.opcode == 0x200C && a.status == 0, "LE scan: on");
    check(sim_event(&s, bytes, &e) && gap_decode_advertising(&e, keep, &seen) == 1,
          "LE scan: an advertising report");
    check(seen.n == 1 && strcmp(seen.f[0].name, "MX Anywhere 3") == 0
          && seen.f[0].transport == GAP_LE_RANDOM && seen.f[0].connectable
          && seen.f[0].hid && seen.f[0].has_appearance
          && seen.f[0].appearance == 0x03C2 && seen.f[0].rssi == -60
          && gap_kind(&seen.f[0]) == GAP_KIND_MOUSE,
          "LE scan: the mouse - random address, HID, appearance Mouse");
    btsim_take(&s, packet, ring_command_with(packet, 0x200C, on, 2));
    check(sim_event(&s, bytes, &e) && btsim_next(&s, bytes, sizeof bytes) == 0,
          "LE scan: on again repeats nothing");
    btsim_take(&s, packet, ring_command_with(packet, 0x200C, off, 2));
    check(sim_event(&s, bytes, &e) && !s.scanning, "LE scan: off");
    check(s.inquiries == 1 && s.names_asked == 2 && s.dropped == 0,
          "btsim: one inquiry, two names asked, nothing dropped");
}

/* Bytes btsim does not send: the older inquiry results, two reports in an
 * event, and every shape cut short. */
static void test_gap_bytes(void)
{
    /* Inquiry Result (02h): two, each its own 14 bytes - a mouse and a
     * gamepad. */
    static const uint8_t two[] = {
        2,
        1, 2, 3, 4, 5, 6, 1, 0, 0, 0x80, 0x25, 0x00, 0, 0,
        7, 8, 9, 10, 11, 12, 1, 0, 0, 0x08, 0x05, 0x00, 0, 0,
    };
    /* With RSSI (22h): a keyboard and mouse together, at -55. */
    static const uint8_t rssi[] = {
        1, 1, 2, 3, 4, 5, 6, 1, 0, 0xC0, 0x05, 0x00, 0, 0, (uint8_t)-55,
    };
    /* Two LE reports: the second a scan response with only a name, the
     * shortened one, and a connectable flag it does not have. */
    static const uint8_t reports[] = {
        HCI_LE_ADVERTISING_REPORT, 2,
        0x00, 0x00, 1, 2, 3, 4, 5, 6, 3, 2, 0x01, 0x06, (uint8_t)-40,
        0x04, 0x00, 1, 2, 3, 4, 5, 7, 4, 3, 0x08, 'A', 'B', 127,
    };
    struct seen seen = { .n = 0 };
    struct hci_event e = { HCI_EVENT_INQUIRY_RESULT, sizeof two, two };
    struct gap_found f;
    uint8_t utf8[80];
    unsigned i;

    check(gap_decode_inquiry(&e, keep, &seen) == 2
          && gap_kind(&seen.f[0]) == GAP_KIND_MOUSE
          && gap_kind(&seen.f[1]) == GAP_KIND_GAMEPAD && !seen.f[0].has_rssi,
          "Inquiry Result: a mouse and a gamepad, no RSSI");
    e.length = sizeof two - 1;
    check(gap_decode_inquiry(&e, keep, &seen) == 0, "Inquiry Result: cut short, none");

    seen.n = 0;
    e.code = HCI_EVENT_INQUIRY_RESULT_RSSI;
    e.params = rssi;
    e.length = sizeof rssi;
    check(gap_decode_inquiry(&e, keep, &seen) == 1 && seen.f[0].rssi == -55
          && gap_kind(&seen.f[0]) == GAP_KIND_KEYBOARD_MOUSE,
          "with RSSI: a keyboard and mouse together, at -55");

    seen.n = 0;
    e.code = HCI_EVENT_LE_META;
    e.params = reports;
    e.length = sizeof reports;
    check(gap_decode_advertising(&e, keep, &seen) == 2 && seen.f[0].connectable
          && seen.f[0].transport == GAP_LE_PUBLIC && seen.f[0].rssi == -40
          && !seen.f[1].connectable && strcmp(seen.f[1].name, "AB") == 0
          && !seen.f[1].name_complete && !seen.f[1].has_rssi,
          "LE: two reports, a scan response's short name, RSSI not available");
    seen.n = 0;
    e.length = sizeof reports - 1;
    check(gap_decode_advertising(&e, keep, &seen) == 1,
          "LE: the second report cut short, the first kept");

    /* Advertising data whose length walks off its end. */
    memset(&f, 0, sizeof f);
    {
        static const uint8_t bad[] = { 3, 0x19, 0xC1, 0x03, 9, 0x09, 'x' };

        f.transport = GAP_CLASSIC;
        gap_read_data(bad, sizeof bad, &f);
        check(f.has_appearance && f.appearance == 0x03C1 && f.name[0] == 0
              && gap_kind(&f) == GAP_KIND_OTHER,
              "data: a name past the end not read; Classic class wins");
        f.transport = GAP_LE_PUBLIC;
        check(gap_kind(&f) == GAP_KIND_KEYBOARD, "data: appearance Keyboard");
        f.appearance = 0x0941;
        check(gap_kind(&f) == GAP_KIND_HEADPHONES, "data: appearance Earbud");
        f.has_appearance = false;
        f.hid = true;
        check(gap_kind(&f) == GAP_KIND_INPUT, "data: HID and nothing more");
    }

    /* A name longer than kept, cut where a character starts: 61 bytes,
     * then a two-byte character over the edge. */
    for (i = 0; i < 61; i++) utf8[i] = 'a';
    utf8[61] = 0xC3; utf8[62] = 0xB1;       /* n with a tilde */
    utf8[63] = 0xC3; utf8[64] = 0xB1;
    gap_copy_name(f.name, sizeof f.name, utf8, 65);
    check(strlen(f.name) == 63 && (uint8_t)f.name[62] == 0xB1,
          "name: 63 bytes, the character before the cut whole");
    utf8[61] = 'a';
    utf8[62] = 0xC3; utf8[63] = 0xB1;       /* now across the cut */
    gap_copy_name(f.name, sizeof f.name, utf8, 64);
    check(strlen(f.name) == 62 && f.name[61] == 'a',
          "name: a character across the cut left out whole");
}


/* ---- ACL data (`bluetooth.md` B5) ------------------------------------- */

/* One ACL packet as a controller sends it: handle, flag, then `data`. */
static unsigned acl(uint8_t *out, uint16_t handle, uint8_t boundary,
                    const uint8_t *data, unsigned length)
{
    return hci_acl_build(out, 300, handle, boundary, data, length);
}

static void test_acl(void)
{
    static struct hci_acl_assembler a;
    /* An L2CAP frame of 9 bytes after its header, to CID 0x0041: Volume 3
     * Part A 3.1's layout, the length first. */
    static const uint8_t frame[13] = {
        0x09, 0x00, 0x41, 0x00, 0xA1, 0x01, 0, 0, 0x0E, 0, 0, 0, 0,
    };
    uint8_t packet[300], big[8];
    struct hci_acl p;
    unsigned n;

    /* The header as 5.4.2 draws it: handle 0x0041, PB 10b, BC 00b is
     * 0x2041 little-endian, then the length. */
    n = acl(packet, 0x0041, HCI_ACL_START, frame, sizeof frame);
    check(n == 17 && packet[0] == 0x41 && packet[1] == 0x20
          && packet[2] == 13 && packet[3] == 0, "acl: header built as 5.4.2");
    check(hci_decode_acl(packet, n, &p) && p.handle == 0x41
          && p.boundary == HCI_ACL_START && p.broadcast == 0 && p.length == 13
          && p.data == packet + 4, "acl: header read back");
    check(!hci_decode_acl(packet, n - 1, &p) && !hci_decode_acl(packet, n + 1, &p)
          && !hci_decode_acl(packet, 3, &p),
          "acl: a length that is not the header's refused");
    check(hci_acl_build(packet, 300, 0x0F00, 0, frame, 4) == 0
          && hci_acl_build(packet, 7, 0x41, 0, frame, 4) == 0
          && hci_acl_build(packet, 8, 0x41, 4, frame, 4) == 0,
          "acl: a handle past 0xEFF, too little room, a flag past 3 refused");
    packet[1] = 0xF0;                       /* PB 11b, BC 11b */
    check(hci_decode_acl(packet, n, &p) && p.boundary == 3 && p.broadcast == 3,
          "acl: both flags read");

    /* Whole in one packet. */
    memset(&a, 0, sizeof a);
    acl(packet, 0x41, HCI_ACL_START, frame, sizeof frame);
    hci_decode_acl(packet, 17, &p);
    check(hci_acl_assemble(&a, &p) == HCI_ACL_WHOLE && a.have == 13
          && memcmp(a.bytes, frame, 13) == 0, "assemble: one packet, whole");

    /* In three: one byte - not even the length yet - then four, then the
     * rest. */
    memset(&a, 0, sizeof a);
    n = acl(packet, 0x41, HCI_ACL_START, frame, 1);
    hci_decode_acl(packet, n, &p);
    check(hci_acl_assemble(&a, &p) == HCI_ACL_MORE, "assemble: one byte, more");
    n = acl(packet, 0x41, HCI_ACL_CONTINUE, frame + 1, 4);
    hci_decode_acl(packet, n, &p);
    check(hci_acl_assemble(&a, &p) == HCI_ACL_MORE, "assemble: five bytes, more");
    n = acl(packet, 0x41, HCI_ACL_CONTINUE, frame + 5, 8);
    hci_decode_acl(packet, n, &p);
    check(hci_acl_assemble(&a, &p) == HCI_ACL_WHOLE && a.have == 13
          && memcmp(a.bytes, frame, 13) == 0, "assemble: three packets, whole");

    /* A continuation after it is whole, and one with no start. */
    check(hci_acl_assemble(&a, &p) == HCI_ACL_REFUSED && a.refused == 1,
          "assemble: a continuation after the end refused");
    memset(&a, 0, sizeof a);
    check(hci_acl_assemble(&a, &p) == HCI_ACL_REFUSED,
          "assemble: a continuation with no start refused");

    /* Past the length the frame said: the frame dropped, not overrun. */
    memset(&a, 0, sizeof a);
    n = acl(packet, 0x41, HCI_ACL_START, frame, 10);
    hci_decode_acl(packet, n, &p);
    hci_acl_assemble(&a, &p);
    n = acl(packet, 0x41, HCI_ACL_CONTINUE, frame, 10);
    hci_decode_acl(packet, n, &p);
    check(hci_acl_assemble(&a, &p) == HCI_ACL_REFUSED && !a.open && a.have == 0,
          "assemble: a continuation past the frame's length refused");

    /* A start whose own bytes run past the length it says. */
    memset(&a, 0, sizeof a);
    n = acl(packet, 0x41, HCI_ACL_START, frame, 13);
    packet[4] = 0x02;                       /* says 2 bytes, carries 9 */
    hci_decode_acl(packet, n, &p);
    check(hci_acl_assemble(&a, &p) == HCI_ACL_REFUSED,
          "assemble: a start longer than its own frame refused");

    /* A frame that says it is longer than kept. */
    memset(&a, 0, sizeof a);
    memcpy(big, frame, 8);
    big[0] = 0xFF;
    big[1] = 0x03;                          /* 1023 bytes after the header */
    n = acl(packet, 0x41, HCI_ACL_START, big, 8);
    hci_decode_acl(packet, n, &p);
    check(hci_acl_assemble(&a, &p) == HCI_ACL_REFUSED,
          "assemble: a frame past HCI_ACL_FRAME_MAX refused");

    /* A start while one is unfinished: that one flushed, this one read. */
    memset(&a, 0, sizeof a);
    n = acl(packet, 0x41, HCI_ACL_START, frame, 6);
    hci_decode_acl(packet, n, &p);
    hci_acl_assemble(&a, &p);
    n = acl(packet, 0x41, HCI_ACL_START, frame, sizeof frame);
    hci_decode_acl(packet, n, &p);
    check(hci_acl_assemble(&a, &p) == HCI_ACL_WHOLE && a.flushed == 1
          && a.have == 13, "assemble: a new start flushes the unfinished");

    /* AMP's flag: not a start, not a continuation. */
    memset(&a, 0, sizeof a);
    n = acl(packet, 0x41, 3, frame, sizeof frame);
    hci_decode_acl(packet, n, &p);
    check(hci_acl_assemble(&a, &p) == HCI_ACL_REFUSED, "assemble: PB 11b refused");

    /* Packets of the largest frame kept, 1020 bytes after the header, in
     * pieces of 17: whole at exactly the end. */
    {
        static uint8_t full[HCI_ACL_FRAME_MAX];
        unsigned at = 0;
        int r = HCI_ACL_MORE;

        memset(full, 0x5A, sizeof full);
        full[0] = (uint8_t)(HCI_ACL_FRAME_MAX - 4u);
        full[1] = (uint8_t)((HCI_ACL_FRAME_MAX - 4u) >> 8);
        memset(&a, 0, sizeof a);
        while (at < sizeof full && r == HCI_ACL_MORE) {
            unsigned piece = sizeof full - at < 17u ? sizeof full - at : 17u;

            n = acl(packet, 0x41, at == 0 ? HCI_ACL_START : HCI_ACL_CONTINUE,
                    full + at, piece);
            hci_decode_acl(packet, n, &p);
            r = hci_acl_assemble(&a, &p);
            at += piece;
        }
        check(r == HCI_ACL_WHOLE && at == sizeof full && a.have == sizeof full,
              "assemble: the largest frame, in pieces of 17");
    }
}

/*
 * **ACL packets off a bulk IN** (B5 step 5): cut at every place a 64-byte
 * read can cut them, two in one read, an empty packet, and a header that
 * says more than any controller may send.
 */
static void test_usb_acl(void)
{
    uint8_t one[4 + 70], two[4 + 3], stream[sizeof one + sizeof two];
    unsigned i, cut;

    one[0] = 0x0B; one[1] = 0x20; one[2] = 70; one[3] = 0;
    for (i = 4; i < sizeof one; i++) one[i] = (uint8_t)i;
    two[0] = 0x0B; two[1] = 0x20; two[2] = 3; two[3] = 0;
    two[4] = 0xA1; two[5] = 0x01; two[6] = 0x02;
    memcpy(stream, one, sizeof one);
    memcpy(stream + sizeof one, two, sizeof two);

    /* Every cut of the stream into two reads gives both packets, whole. */
    for (cut = 1; cut < sizeof stream; cut++) {
        struct hci_usb_acl a;
        unsigned whole = 0, ok = 1, part;

        memset(&a, 0, sizeof a);

        for (part = 0; part < 2; part++) {
            const uint8_t *in = part == 0 ? stream : stream + cut;
            unsigned len = part == 0 ? cut : (unsigned)sizeof stream - cut;
            unsigned off = 0, used;

            while (off < len) {
                int r = hci_usb_acl_take(&a, in + off, len - off, &used);

                off += used;

                if (r == HCI_USB_ACL_WHOLE) {
                    const uint8_t *want = whole == 0 ? one : two;
                    unsigned n = whole == 0 ? sizeof one : sizeof two;

                    ok &= a.have == n && memcmp(a.bytes, want, n) == 0;
                    whole++;
                } else if (r == HCI_USB_ACL_LOST) {
                    ok = 0;
                }
            }
        }

        if (!(ok && whole == 2 && a.lost == 0)) {
            check(0, "usb acl: two packets cut in two reads");
            return;
        }
    }
    check(1, "usb acl: two packets, every cut into two reads");

    /* An empty packet - a header and nothing - is whole on its own. */
    {
        struct hci_usb_acl a;
        uint8_t empty[4] = { 0x0B, 0x20, 0, 0 };
        unsigned used;

        memset(&a, 0, sizeof a);
        check(hci_usb_acl_take(&a, empty, 4, &used) == HCI_USB_ACL_WHOLE
              && used == 4 && a.have == 4, "usb acl: an empty packet");
    }

    /* A header saying 1022 bytes is lost, the read with it; the next read
     * starts again. */
    {
        struct hci_usb_acl a;
        uint8_t bad[8] = { 0x0B, 0x20, 0xFE, 0x03, 1, 2, 3, 4 };
        unsigned used;

        memset(&a, 0, sizeof a);
        check(hci_usb_acl_take(&a, bad, sizeof bad, &used) == HCI_USB_ACL_LOST
              && used == sizeof bad && a.lost == 1 && a.have == 0,
              "usb acl: a header past the most is lost with its read");
        check(hci_usb_acl_take(&a, two, sizeof two, &used) == HCI_USB_ACL_WHOLE
              && a.have == sizeof two, "usb acl: the next read starts again");
    }

    /* The most a controller may send, 1021 bytes, across sixteen reads. */
    {
        static uint8_t big[HCI_USB_ACL_MAX];
        struct hci_usb_acl a;
        unsigned off = 0, used, whole = 0;

        memset(&a, 0, sizeof a);
        big[0] = 0x0B; big[1] = 0x20; big[2] = 1021 & 0xFF; big[3] = 1021 >> 8;
        for (i = 4; i < sizeof big; i++) big[i] = (uint8_t)(i * 7);

        while (off < sizeof big) {
            unsigned n = sizeof big - off < 64 ? (unsigned)sizeof big - off : 64;
            unsigned at = 0;

            while (at < n) {
                if (hci_usb_acl_take(&a, big + off + at, n - at, &used)
                    == HCI_USB_ACL_WHOLE) {
                    whole++;
                }
                at += used;
            }
            off += n;
        }
        check(whole == 1 && a.have == sizeof big
              && memcmp(a.bytes, big, sizeof big) == 0,
              "usb acl: the longest packet, in 64-byte reads");
    }
}

/*
 * **The AX201's firmware, sent to `btsim`'s Intel chip** (B3): the real
 * `ibt-19-0-4.sfi`, read from `assets/`, found under the link the chip's
 * version names, sent fragment by fragment and held byte for byte, booted,
 * its DDC written; and four controls.
 */
static uint8_t *sfi, *ddc, *sfi_bad;
static size_t sfi_size, ddc_size;
static int carry_sfi = 1;

static uint8_t *slurp(const char *path, size_t *size)
{
    FILE *f = fopen(path, "rb");
    uint8_t *b;
    long n;

    if (f == NULL) {
        return NULL;
    }
    fseek(f, 0, SEEK_END);
    n = ftell(f);
    fseek(f, 0, SEEK_SET);
    b = malloc((size_t)n);
    if (b == NULL || fread(b, 1, (size_t)n, f) != (size_t)n) {
        fclose(f);
        free(b);
        return NULL;
    }
    fclose(f);
    *size = (size_t)n;
    return b;
}

static const uint8_t *found_good(const char *path, size_t *length)
{
    if (carry_sfi && strcmp(path, "intel/ibt-19-0-4.sfi") == 0) {
        *length = sfi_size;
        return sfi;
    }
    if (strcmp(path, "intel/ibt-19-0-4.ddc") == 0) {
        *length = ddc_size;
        return ddc;
    }
    return NULL;
}

static const uint8_t *found_bad(const char *path, size_t *length)
{
    if (strcmp(path, "intel/ibt-19-0-4.sfi") == 0) {
        *length = sfi_size;
        return sfi_bad;
    }
    return found_good(path, length);
}

struct walk {
    int  done, failed;
    char said[1024];
};

/* The stack's side, as `bluetooth.c` carries it: each command into the
 * chip, the transport told of bootloader mode unless `deaf`, and every
 * packet back into the module. */
static void walk_intel(struct btsim *sim, intelfw_find find, int deaf,
                       struct walk *w)
{
    static struct intelfw f;
    struct intelfw_out out;
    unsigned long now = 1000;
    unsigned rounds;

    memset(w, 0, sizeof *w);
    intelfw_start(&f, find, &out);

    for (rounds = 0; rounds < 20000u; rounds++) {
        uint8_t packet[BTSIM_PACKET_MAX + 4];
        unsigned n;

        if (out.say[0] != '\0' && strlen(w->said) + strlen(out.say) + 2
            < sizeof w->said) {
            strcat(w->said, out.say);
            strcat(w->said, "\n");
        }
        if (out.bootloader >= 0 && !deaf) {
            btsim_intel_transport(sim, out.bootloader == 1);
        }
        if (out.command) {
            packet[0] = HCI_PACKET_COMMAND;
            packet[1] = (uint8_t)out.opcode;
            packet[2] = (uint8_t)(out.opcode >> 8);
            packet[3] = out.length;
            memcpy(packet + 4, out.params, out.length);
            btsim_take(sim, packet, 4u + out.length);
        }

        if (f.state == INTELFW_DONE) { w->done = 1; return; }
        if (f.state == INTELFW_FAILED) { w->failed = 1; return; }

        intelfw_out_clear(&out);
        n = btsim_next(sim, packet, sizeof packet);
        now += 1;

        if (n == 0) {
            intelfw_tick(&f, now + 10000u, &out);
            continue;
        }

        if (packet[0] == HCI_PACKET_EVENT) {
            struct hci_event e;
            struct hci_answer a;

            if (hci_decode_event(packet + 1, n - 1u, &e)) {
                if (hci_decode_answer(&e, &a)) {
                    (void)intelfw_answered(&f, &a, now, &out);
                } else {
                    (void)intelfw_event(&f, &e, now, &out);
                }
            }
        }
    }
}

static void test_intel_firmware(void)
{
    static struct btsim sim;
    struct hci_intel_version v;
    struct walk w;
    char name[48];
    uint32_t address;
    uint8_t num, ww, yy;

    /* Names, and linux-firmware's links. */
    memset(&v, 0, sizeof v);
    v.hw_variant = 0x13; v.hw_revision = 32; v.fw_revision = 4;
    check(intelfw_file_name(&v, "sfi", name, sizeof name)
          && strcmp(name, "intel/ibt-19-0-4.sfi") == 0,
          "intel: ibt-19-32-4 is a link to ibt-19-0-4");
    v.hw_revision = 0; v.fw_revision = 4;
    check(intelfw_file_name(&v, "ddc", name, sizeof name)
          && strcmp(name, "intel/ibt-19-0-4.ddc") == 0,
          "intel: ibt-19-0-4 is its own name");
    v.hw_variant = 0x14; v.hw_revision = 1; v.fw_revision = 3;
    check(intelfw_file_name(&v, "sfi", name, sizeof name)
          && strcmp(name, "intel/ibt-20-1-3.sfi") == 0,
          "intel: an AX200's name");
    v.hw_variant = 0x0b;
    check(!intelfw_file_name(&v, "sfi", name, sizeof name),
          "intel: SfP's naming is refused");

    sfi = slurp("assets/firmware/intel/ibt-19-0-4.sfi", &sfi_size);
    ddc = slurp("assets/firmware/intel/ibt-19-0-4.ddc", &ddc_size);
    check(sfi != NULL && ddc != NULL, "intel: the firmware files read");
    if (sfi == NULL || ddc == NULL) {
        return;
    }

    check(intelfw_boot_params(sfi, sfi_size, &address, &num, &ww, &yy)
          && address == 0x00024800u && num == 83 && ww == 7 && yy == 26,
          "intel: the file's boot address and build");

    /* The whole conversation. */
    btsim_start(&sim);
    check(btsim_intel(&sim, sfi, sfi_size), "intel: btsim takes the file");
    walk_intel(&sim, found_good, 0, &w);
    check(w.done && sim.intel.booted && !sim.intel.wrong
          && sim.intel.data_at == sfi_size,
          "intel: sent byte for byte and booted");
    check(sim.intel.fragments > 3000u && sim.intel.refused == 0,
          "intel: every fragment in bootloader mode");
    check(sim.intel.ddc == 2, "intel: the DDC's two entries written");
    check(strstr(w.said, "sending intel/ibt-19-0-4.sfi, build 83 week 7 of 2026")
          != NULL && strstr(w.said, "boot at 0x00024800") != NULL,
          "intel: the log names the file, its build and boot address");
    check(strstr(w.said, "Intel firmware running: build 83") != NULL,
          "intel: the log says it runs");
    if (!w.done) {
        printf("%s", w.said);
    }

    /* A stack that starts again finds it running, and sends nothing. */
    {
        unsigned before = sim.intel.fragments;

        walk_intel(&sim, found_good, 0, &w);
        check(w.done && sim.intel.fragments == before
              && strstr(w.said, "already running") != NULL,
              "intel: already running after a restart");
    }

    /* Control: the transport never told - Secure Send refused. */
    btsim_start(&sim);
    (void)btsim_intel(&sim, sfi, sfi_size);
    walk_intel(&sim, found_good, 1, &w);
    check(w.failed && !sim.intel.booted && sim.intel.refused == 1
          && strstr(w.said, "refused a fragment") != NULL,
          "intel control: no bootloader mode, no firmware");

    /* Control: one byte of the data changed - the bootloader says no. */
    sfi_bad = malloc(sfi_size);
    memcpy(sfi_bad, sfi, sfi_size);
    sfi_bad[700] ^= 0x40;       /* inside the first command's parameters */
    btsim_start(&sim);
    (void)btsim_intel(&sim, sfi, sfi_size);
    walk_intel(&sim, found_bad, 0, &w);
    check(w.failed && !sim.intel.booted && sim.intel.wrong
          && strstr(w.said, "refused the firmware") != NULL,
          "intel control: a changed byte is refused");

    /* Control: the file not carried - said by name. */
    carry_sfi = 0;
    btsim_start(&sim);
    (void)btsim_intel(&sim, sfi, sfi_size);
    walk_intel(&sim, found_good, 0, &w);
    carry_sfi = 1;
    check(w.failed && sim.intel.fragments == 0
          && strstr(w.said, "intel/ibt-19-0-4.sfi is not in this image") != NULL,
          "intel control: a missing file is named");

    free(sfi_bad);
}

int main(void)
{
    test_adapter();
    test_voice_ignored();
    test_cut_short();
    test_malformed();
    test_not_bluetooth();
    test_setting_one_first();
    test_two_radios();
    test_commands();
    test_answers();
    test_bad_answers();
    test_assembly();
    test_btsim();
    test_intel();
    test_nearby();
    test_gap_bytes();
    test_acl();
    test_usb_acl();
    test_intel_firmware();

    printf("btdecode: %d checks, %d failed\n", checks + fails, fails);

    return fails == 0 ? 0 : 1;
}
