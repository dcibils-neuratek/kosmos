/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * USB configuration descriptors, asked the awkward questions on the host.
 *
 * The xHCI driver reads a device's configuration to find a mouse in it, and
 * QEMU's mouse sends exactly one configuration, well formed. So what QEMU
 * cannot produce is built here a byte at a time: a length of zero, a
 * descriptor that runs past the end, a total longer than what arrived, a
 * mouse whose endpoint faces the wrong way - and two well-formed ones, each
 * with a source that is not this project. QEMU's is laid out from the
 * declarations in `hw/usb/dev-hid.c`, with the HID descriptor between the
 * interface and its endpoint as HID 1.11 F.3 requires; the keyboard-and-mouse
 * pair is HID 1.11's Appendix E, byte for byte.
 *
 * Same split as `tools/test_smbiosdecode.c`, for the same reason.
 */

#include <stdio.h>
#include <string.h>

#include "../user/drivers/usb/usb_decode.h"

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

/* QEMU 11.1.1's usb-mouse at high speed: configuration, interface, HID
 * descriptor, endpoint. 34 bytes. */
static const uint8_t qemu_mouse[] = {
    0x09, 0x02, 0x22, 0x00, 0x01, 0x01, 0x06, 0xa0, 0x32,
    0x09, 0x04, 0x00, 0x00, 0x01, 0x03, 0x01, 0x02, 0x00,
    0x09, 0x21, 0x01, 0x00, 0x00, 0x01, 0x22, 0x34, 0x00,
    0x07, 0x05, 0x81, 0x03, 0x04, 0x00, 0x07,
};

/* Where the pieces of `qemu_mouse` begin. */
#define AT_IFACE    9
#define AT_HID      18
#define AT_EP       27

/* HID 1.11 Appendix E: E.2 to E.5, a boot keyboard, then E.7 to E.9, a boot
 * mouse. 59 bytes. */
static const uint8_t hid_example[] = {
    0x09, 0x02, 0x3b, 0x00, 0x02, 0x01, 0x00, 0xa0, 0x32,
    0x09, 0x04, 0x00, 0x00, 0x01, 0x03, 0x01, 0x01, 0x00,
    0x09, 0x21, 0x01, 0x01, 0x00, 0x01, 0x22, 0x3f, 0x00,
    0x07, 0x05, 0x81, 0x03, 0x08, 0x00, 0x0a,
    0x09, 0x04, 0x01, 0x00, 0x01, 0x03, 0x01, 0x02, 0x00,
    0x09, 0x21, 0x01, 0x01, 0x00, 0x01, 0x22, 0x32, 0x00,
    0x07, 0x05, 0x82, 0x03, 0x08, 0x00, 0x0a,
};

/* A stick: mass storage, bulk only, two bulk endpoints. 32 bytes. */
static const uint8_t stick[] = {
    0x09, 0x02, 0x20, 0x00, 0x01, 0x01, 0x00, 0x80, 0x32,
    0x09, 0x04, 0x00, 0x00, 0x02, 0x08, 0x06, 0x50, 0x00,
    0x07, 0x05, 0x81, 0x02, 0x00, 0x02, 0x00,
    0x07, 0x05, 0x02, 0x02, 0x00, 0x02, 0x00,
};

/* Where the pieces of `stick` begin. */
#define AT_STICK_IFACE  9
#define AT_STICK_IN     18
#define AT_STICK_OUT    25

/* QEMU 11.1.1's usb-storage at SuperSpeed, laid out from the declarations in
 * `hw/usb/dev-storage.c`: 1024-byte bulk endpoints, IN 1 and OUT 2, each
 * followed by a SuperSpeed Endpoint Companion with a burst of 15. 44 bytes. */
static const uint8_t superspeed_stick[] = {
    0x09, 0x02, 0x2c, 0x00, 0x01, 0x01, 0x06, 0xc0, 0x00,
    0x09, 0x04, 0x00, 0x00, 0x02, 0x08, 0x06, 0x50, 0x00,
    0x07, 0x05, 0x81, 0x02, 0x00, 0x04, 0x00,
    0x06, 0x30, 0x0f, 0x00, 0x00, 0x00,
    0x07, 0x05, 0x02, 0x02, 0x00, 0x04, 0x00,
    0x06, 0x30, 0x0f, 0x00, 0x00, 0x00,
};

/* Where each companion's bMaxBurst is in `superspeed_stick`. */
#define AT_IN_BURST     27
#define AT_OUT_BURST    40

/*
 * An Xbox 360 controller, 045e:028e. Interface 0 byte for byte as its
 * published dump gives it - FFh/5Dh/01h, its 17-byte descriptor of type 21h,
 * interrupt IN 81h of 32 bytes every 4 frames and interrupt OUT 01h - and
 * interface 1, the headset's (FFh/5Dh/03h), shortened to one endpoint of its
 * four, its 27-byte descriptor's first fourteen bytes as the dump shows them
 * and the rest zeroes. The real pad has two interfaces more; they are not
 * the pad and the walk never reaches them. 92 bytes.
 */
static const uint8_t xbox360[] = {
    0x09, 0x02, 0x5c, 0x00, 0x02, 0x01, 0x00, 0xa0, 0xfa,
    0x09, 0x04, 0x00, 0x00, 0x02, 0xff, 0x5d, 0x01, 0x00,
    0x11, 0x21, 0x00, 0x01, 0x01, 0x25, 0x81, 0x14, 0x00, 0x00, 0x00, 0x00,
    0x13, 0x01, 0x08, 0x00, 0x00,
    0x07, 0x05, 0x81, 0x03, 0x20, 0x00, 0x04,
    0x07, 0x05, 0x01, 0x03, 0x20, 0x00, 0x08,
    0x09, 0x04, 0x01, 0x00, 0x04, 0xff, 0x5d, 0x03, 0x00,
    0x1b, 0x21, 0x00, 0x01, 0x01, 0x01, 0x82, 0x40, 0x01, 0x02, 0x20, 0x16,
    0x83, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00,
    0x07, 0x05, 0x82, 0x03, 0x20, 0x00, 0x02,
};

_Static_assert(sizeof(xbox360) == 0x5c, "the 360's wTotalLength is its size");

/*
 * An Xbox One or Series pad, laid out from Microsoft's [MS-GIPUSB] rather
 * than a dump: interface 0, FFh/47h/D0h, with two 64-byte interrupt
 * endpoints every 4 ms - the OUT listed first - then the audio interface,
 * the same class, whose alternate 1 has isochronous endpoints, and a third
 * with none. 73 bytes.
 */
static const uint8_t xboxone[] = {
    0x09, 0x02, 0x49, 0x00, 0x03, 0x01, 0x00, 0xa0, 0xfa,
    0x09, 0x04, 0x00, 0x00, 0x02, 0xff, 0x47, 0xd0, 0x00,
    0x07, 0x05, 0x02, 0x03, 0x40, 0x00, 0x04,
    0x07, 0x05, 0x82, 0x03, 0x40, 0x00, 0x04,
    0x09, 0x04, 0x01, 0x00, 0x00, 0xff, 0x47, 0xd0, 0x00,
    0x09, 0x04, 0x01, 0x01, 0x02, 0xff, 0x47, 0xd0, 0x00,
    0x07, 0x05, 0x03, 0x01, 0xe4, 0x00, 0x01,
    0x07, 0x05, 0x83, 0x01, 0x40, 0x00, 0x01,
    0x09, 0x04, 0x02, 0x00, 0x00, 0xff, 0x47, 0xd0, 0x00,
};

_Static_assert(sizeof(xboxone) == 0x49, "the One's wTotalLength is its size");

#define AT_ONE_OUT      20              /* interface 0's OUT's address */

#define AT_PAD_PROTOCOL 16              /* interface 0's bInterfaceProtocol */
#define AT_PAD_IN       37              /* its IN endpoint's address */

/*
 * **A USB Ethernet adapter**: Diego's LINKON USB-C one, a Realtek RTL8153,
 * 0bda:8153, read on this Mac on 21 September with libusb's
 * `libusb_get_descriptor` - both of its configurations, byte for byte.
 *
 * The first is Realtek's own interface, class FFh, which only a Realtek
 * driver speaks. The second is CDC-ECM, which is what macOS runs it in and
 * what Kosmos will (`roadmap.md` 5m).
 */
static const uint8_t rtl8153_vendor[] = {
    0x09, 0x02, 0x39, 0x00, 0x01, 0x01, 0x00, 0xa0, 0x24,
    0x09, 0x04, 0x00, 0x00, 0x03, 0xff, 0xff, 0x00, 0x00,
    0x07, 0x05, 0x81, 0x02, 0x00, 0x04, 0x00,
    0x06, 0x30, 0x03, 0x00, 0x00, 0x00,
    0x07, 0x05, 0x02, 0x02, 0x00, 0x04, 0x00,
    0x06, 0x30, 0x03, 0x00, 0x00, 0x00,
    0x07, 0x05, 0x83, 0x03, 0x02, 0x00, 0x08,
    0x06, 0x30, 0x00, 0x00, 0x02, 0x00,
};

static const uint8_t rtl8153_ecm[] = {
    0x09, 0x02, 0x62, 0x00, 0x02, 0x02, 0x00, 0xa0, 0x24,
    /* interface 0: Communications, ECM */
    0x09, 0x04, 0x00, 0x00, 0x01, 0x02, 0x06, 0x00, 0x05,
    0x05, 0x24, 0x00, 0x10, 0x01,                   /* Header, CDC 1.10 */
    0x05, 0x24, 0x06, 0x00, 0x01,                   /* Union: 0 controls 1 */
    0x0d, 0x24, 0x0f, 0x03, 0x00, 0x00, 0x00, 0x00, /* Ethernet: MAC in string 3 */
    0xea, 0x05, 0x00, 0x00, 0x00,                   /* frames up to 1514 */
    0x07, 0x05, 0x83, 0x03, 0x10, 0x00, 0x08,       /* interrupt IN 3 */
    0x06, 0x30, 0x00, 0x00, 0x08, 0x00,
    /* interface 1, setting 0: Data, and no endpoints */
    0x09, 0x04, 0x01, 0x00, 0x00, 0x0a, 0x00, 0x00, 0x00,
    /* interface 1, setting 1: Data, bulk IN 1 and bulk OUT 2 */
    0x09, 0x04, 0x01, 0x01, 0x02, 0x0a, 0x00, 0x00, 0x04,
    0x07, 0x05, 0x81, 0x02, 0x00, 0x04, 0x00,
    0x06, 0x30, 0x03, 0x00, 0x00, 0x00,
    0x07, 0x05, 0x02, 0x02, 0x00, 0x04, 0x00,
    0x06, 0x30, 0x03, 0x00, 0x00, 0x00,
};

#define AT_UNION_CONTROL  26            /* the Union's bControlInterface */
#define AT_UNION_DATA     27            /* its bSubordinateInterface0 */
#define AT_ETHERNET_TYPE  30            /* the Ethernet descriptor's subtype */
#define AT_MAC_STRING     31            /* its iMACAddress */
#define AT_DATA_ONE       54            /* interface 1, setting 0 */
#define AT_DATA_CLASS     68            /* setting 1's bInterfaceClass */
#define AT_ECM_IN_BURST   81            /* the bulk IN's bMaxBurst */

/* String 3 of the same adapter: "00E04C680286", UTF-16LE. */
static const uint8_t rtl8153_mac[] = {
    26, 3, '0', 0, '0', 0, 'E', 0, '0', 0, '4', 0, 'C', 0,
    '6', 0, '8', 0, '0', 0, '2', 0, '8', 0, '6', 0,
};

/* `rtl8153_ecm`, decoded as an adapter, with one byte changed. */
static struct usb_ecm ecm_with(unsigned at, uint8_t value)
{
    uint8_t copy[sizeof(rtl8153_ecm)];
    struct usb_ecm got;

    memcpy(copy, rtl8153_ecm, sizeof(copy));
    copy[at] = value;
    usb_decode_ecm(copy, sizeof(copy), &got);
    return got;
}

/* `rtl8153_mac` with one byte changed; true if it still decoded. */
static int mac_with(unsigned at, uint8_t value)
{
    uint8_t copy[sizeof(rtl8153_mac)];
    uint8_t mac[6];

    memcpy(copy, rtl8153_mac, sizeof(copy));
    copy[at] = value;
    return usb_decode_mac(copy, sizeof(copy), mac);
}

static struct usb_config decode(const uint8_t *bytes, unsigned length)
{
    struct usb_config got;

    usb_decode_config(bytes, length, &got);
    return got;
}

/* `qemu_mouse` with one byte changed. */
static struct usb_config mouse_with(unsigned at, uint8_t value)
{
    uint8_t copy[sizeof(qemu_mouse)];

    memcpy(copy, qemu_mouse, sizeof(copy));
    copy[at] = value;
    return decode(copy, sizeof(copy));
}

/* `stick` with one byte changed. */
static struct usb_config stick_with(unsigned at, uint8_t value)
{
    uint8_t copy[sizeof(stick)];

    memcpy(copy, stick, sizeof(copy));
    copy[at] = value;
    return decode(copy, sizeof(copy));
}

static int is_stick(struct usb_config got, unsigned in, unsigned out,
                    unsigned in_packet, unsigned out_packet, unsigned in_burst,
                    unsigned out_burst)
{
    return got.kind == USB_CONFIG_BULK_ONLY && got.bulk_in == in
        && got.bulk_out == out && got.bulk_in_packet == in_packet
        && got.bulk_out_packet == out_packet && got.bulk_in_burst == in_burst
        && got.bulk_out_burst == out_burst;
}

static int no_stick(struct usb_config got)
{
    return got.bulk_in == 0 && got.bulk_out == 0 && got.bulk_in_packet == 0
        && got.bulk_out_packet == 0 && got.storage_interface == 0;
}

/* HID 1.11 E.10, byte for byte: three buttons, five bits of padding, X and
 * Y a byte each. 50 bytes, the length E.8's HID descriptor gives it. */
static const uint8_t e10_mouse[] = {
    0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x09, 0x01, 0xa1, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x03, 0x15, 0x00, 0x25, 0x01,
    0x95, 0x03, 0x75, 0x01, 0x81, 0x02, 0x95, 0x01, 0x75, 0x05,
    0x81, 0x01, 0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81,
    0x25, 0x7f, 0x75, 0x08, 0x95, 0x02, 0x81, 0x06, 0xc0, 0xc0,
};

/* Where E.10's pieces are: the Usage Page before X, the X and Y Report
 * Size's data, and the X and Y Input's data. */
#define E10_PAGE_XY     32
#define E10_SIZE_XY     43
#define E10_INPUT_XY    47
#define E10_LOGICAL_MIN 39

/* QEMU 11.1.1's usb-mouse, from `qemu_mouse_hid_report_descriptor` in
 * `hw/usb/dev-hid.c`: five buttons, three bits of padding, X, Y and a wheel.
 * 52 bytes, the length `qemu_mouse`'s HID descriptor gives it. */
static const uint8_t qemu_report[] = {
    0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x09, 0x01, 0xa1, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x05, 0x15, 0x00, 0x25, 0x01,
    0x95, 0x05, 0x75, 0x01, 0x81, 0x02, 0x95, 0x01, 0x75, 0x03,
    0x81, 0x01, 0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x09, 0x38,
    0x15, 0x81, 0x25, 0x7f, 0x75, 0x08, 0x95, 0x03, 0x81, 0x06,
    0xc0, 0xc0,
};

/*
 * **Made here, not read off a mouse**: sixteen buttons in two bytes, then X
 * and Y in sixteen bits each, then a wheel - a gaming mouse's shape, and the
 * likeliest reading of the ThinkPad's 04d9:fc38, whose reports moved the
 * arrow down when it moved right. Read as a boot report, the second byte is
 * the upper buttons, always 0, and the third is X.
 */
static const uint8_t sixteen_buttons[] = {
    0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x09, 0x01, 0xa1, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x10, 0x15, 0x00, 0x25, 0x01,
    0x95, 0x10, 0x75, 0x01, 0x81, 0x02,
    0x05, 0x01, 0x16, 0x01, 0x80, 0x26, 0xff, 0x7f,
    0x09, 0x30, 0x09, 0x31, 0x75, 0x10, 0x95, 0x02, 0x81, 0x06,
    0x09, 0x38, 0x15, 0x81, 0x25, 0x7f, 0x75, 0x08, 0x95, 0x01, 0x81, 0x06,
    0xc0, 0xc0,
};

/* E.10 as Report ID 1, then a consumer control as Report ID 2: a
 * sixteen-bit array, which is stepped over. */
static const uint8_t with_id[] = {
    0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x85, 0x01, 0x09, 0x01, 0xa1, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x03, 0x15, 0x00, 0x25, 0x01,
    0x95, 0x03, 0x75, 0x01, 0x81, 0x02, 0x95, 0x01, 0x75, 0x05, 0x81, 0x01,
    0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81, 0x25, 0x7f,
    0x75, 0x08, 0x95, 0x02, 0x81, 0x06, 0xc0, 0xc0,
    0x05, 0x0c, 0x09, 0x01, 0xa1, 0x01, 0x85, 0x02, 0x15, 0x00, 0x26, 0xff,
    0x03, 0x19, 0x00, 0x2a, 0xff, 0x03, 0x75, 0x10, 0x95, 0x01, 0x81, 0x00,
    0xc0,
};

/*
 * A keyboard as Report ID 1 - eight modifier bits on the keyboard page, six
 * key bytes as an array - and the mouse as Report ID 2: five buttons and
 * three bits of padding, X and Y as four-byte usages with the Button page
 * still in force, and a Push, a four-bit field and a Pop, after which a
 * constant field is sixteen bits again. 44 bits of report.
 */
static const uint8_t keyboard_then_mouse[] = {
    0x05, 0x01, 0x09, 0x06, 0xa1, 0x01, 0x85, 0x01,
    0x05, 0x07, 0x19, 0xe0, 0x29, 0xe7, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01,
    0x95, 0x08, 0x81, 0x02,
    0x95, 0x06, 0x75, 0x08, 0x15, 0x00, 0x25, 0x65, 0x19, 0x00, 0x29, 0x65,
    0x81, 0x00, 0xc0,
    0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x85, 0x02,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x05, 0x15, 0x00, 0x25, 0x01, 0x95, 0x05,
    0x75, 0x01, 0x81, 0x02,
    0x95, 0x03, 0x81, 0x01,
    0x0b, 0x30, 0x00, 0x01, 0x00, 0x0b, 0x31, 0x00, 0x01, 0x00,
    0x15, 0x81, 0x25, 0x7f, 0x75, 0x08, 0x95, 0x02, 0x81, 0x06,
    0xa4, 0x75, 0x04, 0x95, 0x01, 0x09, 0x38, 0x81, 0x06, 0xb4,
    0x81, 0x01,
    0xc0,
};

static struct usb_mouse_report layout(const uint8_t *bytes, unsigned length)
{
    struct usb_mouse_report got;

    usb_decode_mouse_report(bytes, length, &got);
    return got;
}

static int laid_out(struct usb_mouse_report r, unsigned id, unsigned buttons,
                    unsigned buttons_at, unsigned x_at, unsigned x_bits,
                    unsigned y_at, unsigned y_bits, unsigned bits)
{
    return r.ok && r.id == id && r.buttons == buttons
        && r.buttons_at == buttons_at && r.x_at == x_at && r.x_bits == x_bits
        && r.y_at == y_at && r.y_bits == y_bits && r.bits == bits;
}

/* E.10 with `prefix` in front of it, into `out`; the length. */
static unsigned before_e10(uint8_t *out, const uint8_t *prefix, unsigned n)
{
    memcpy(out, prefix, n);
    memcpy(out + n, e10_mouse, sizeof(e10_mouse));
    return n + sizeof(e10_mouse);
}

/*
 * **A Realtek Wi-Fi dongle's configuration**, laid out as Linux's
 * `rtl8xxxu_parse_usb` expects an RTL8188EUS's to be: one interface,
 * FFh/FFh/FFh, a bulk IN, two bulk OUTs and an interrupt IN, at high
 * speed. Built here from that shape, not captured from a dongle. 46 bytes.
 */
static const uint8_t rtl_wifi[] = {
    0x09, 0x02, 0x2e, 0x00, 0x01, 0x01, 0x00, 0x80, 0xfa,
    0x09, 0x04, 0x00, 0x00, 0x04, 0xff, 0xff, 0xff, 0x00,
    0x07, 0x05, 0x81, 0x02, 0x00, 0x02, 0x00,
    0x07, 0x05, 0x02, 0x02, 0x00, 0x02, 0x00,
    0x07, 0x05, 0x84, 0x03, 0x40, 0x00, 0x01,
    0x07, 0x05, 0x03, 0x02, 0x00, 0x02, 0x00,
};

#define AT_RTL_IFACE 9
#define AT_RTL_IN    18
#define AT_RTL_OUT1  25
#define AT_RTL_INT   32
#define AT_RTL_OUT2  39

static void test_vendor_bulk(void)
{
    struct usb_vendor_bulk v;
    uint8_t buf[sizeof(rtl_wifi) + 64];
    unsigned n;

    usb_decode_vendor_bulk(rtl_wifi, sizeof(rtl_wifi), &v);
    check(v.ok && v.configuration == 1 && v.interface == 0,
          "vendor bulk: the dongle's interface was not found");
    check(v.bulk_in == 1 && v.bulk_in_packet == 512,
          "vendor bulk: the bulk IN is wrong");
    check(v.outs == 2 && v.bulk_out[0] == 2 && v.bulk_out[1] == 3
          && v.bulk_out_packet[0] == 512 && v.bulk_out_packet[1] == 512
          && !v.more_outs,
          "vendor bulk: the OUTs are not 2 then 3, in descriptor order");

    /* The OUTs in the other order are kept in that order. */
    memcpy(buf, rtl_wifi, sizeof(rtl_wifi));
    buf[AT_RTL_OUT1 + 2] = 0x03;
    buf[AT_RTL_OUT2 + 2] = 0x02;
    usb_decode_vendor_bulk(buf, sizeof(rtl_wifi), &v);
    check(v.ok && v.outs == 2 && v.bulk_out[0] == 3 && v.bulk_out[1] == 2,
          "vendor bulk: the OUTs were sorted, not kept as described");

    /* Every length short of the whole: nothing past it is read, and an
     * endpoint cut off is not found. */
    for (n = 0; n < sizeof(rtl_wifi); n++) {
        usb_decode_vendor_bulk(rtl_wifi, n, &v);
        if (n < AT_RTL_IFACE + 9) {
            check(!v.ok, "vendor bulk: found with its interface cut off");
        } else if (n < AT_RTL_OUT2 + 7) {
            check(v.ok && v.outs < 2, "vendor bulk: an OUT found past the end");
        }
    }

    /* A length of zero, and one past the end, stop the walk. */
    memcpy(buf, rtl_wifi, sizeof(rtl_wifi));
    buf[AT_RTL_OUT1] = 0;
    usb_decode_vendor_bulk(buf, sizeof(rtl_wifi), &v);
    check(v.ok && v.bulk_in == 1 && v.outs == 0,
          "vendor bulk: a zero length did not stop the walk");
    memcpy(buf, rtl_wifi, sizeof(rtl_wifi));
    buf[AT_RTL_OUT2] = 0x20;
    usb_decode_vendor_bulk(buf, sizeof(rtl_wifi), &v);
    check(v.ok && v.outs == 1, "vendor bulk: a descriptor past the end was read");

    /* Not FFh/FFh/FFh, or not setting 0: not this. */
    memcpy(buf, rtl_wifi, sizeof(rtl_wifi));
    buf[AT_RTL_IFACE + 6] = 0x5d;
    usb_decode_vendor_bulk(buf, sizeof(rtl_wifi), &v);
    check(!v.ok && v.bulk_in == 0 && v.configuration == 0,
          "vendor bulk: an FFh/5Dh interface taken, or not all zero");
    memcpy(buf, rtl_wifi, sizeof(rtl_wifi));
    buf[AT_RTL_IFACE + 3] = 1;
    usb_decode_vendor_bulk(buf, sizeof(rtl_wifi), &v);
    check(!v.ok, "vendor bulk: alternate setting 1 taken");

    /* A HID interface first: its endpoints are not the dongle's. */
    {
        uint8_t two[9 + sizeof(qemu_mouse) - AT_IFACE + sizeof(rtl_wifi) - 9];
        size_t k = 0;

        memcpy(two, rtl_wifi, 9);
        k = 9;
        memcpy(two + k, qemu_mouse + AT_IFACE, sizeof(qemu_mouse) - AT_IFACE);
        k += sizeof(qemu_mouse) - AT_IFACE;
        memcpy(two + k, rtl_wifi + 9, sizeof(rtl_wifi) - 9);
        k += sizeof(rtl_wifi) - 9;
        two[2] = (uint8_t)k;
        usb_decode_vendor_bulk(two, (unsigned)k, &v);
        check(v.ok && v.bulk_in == 1 && v.outs == 2,
              "vendor bulk: a HID interface's endpoint taken as the dongle's");
    }

    /* A second FFh interface after the first: only the first is read. */
    {
        uint8_t two[sizeof(rtl_wifi) + 9 + 7];
        static const uint8_t more[] = {
            0x09, 0x04, 0x01, 0x00, 0x01, 0xff, 0xff, 0xff, 0x00,
            0x07, 0x05, 0x05, 0x02, 0x00, 0x02, 0x00,
        };

        memcpy(two, rtl_wifi, sizeof(rtl_wifi));
        memcpy(two + sizeof(rtl_wifi), more, sizeof(more));
        usb_decode_vendor_bulk(two, sizeof(two), &v);
        check(v.ok && v.interface == 0 && v.outs == 2,
              "vendor bulk: a second interface's OUT taken");
    }

    /* Five bulk OUTs: four kept, and said. */
    {
        uint8_t five[9 + 9 + 5 * 7];
        unsigned k = 18, i;

        memcpy(five, rtl_wifi, 18);
        for (i = 0; i < 5; i++, k += 7) {
            const uint8_t ep[7] = { 0x07, 0x05, (uint8_t)(2 + i), 0x02, 0x00, 0x02, 0x00 };
            memcpy(five + k, ep, 7);
        }
        usb_decode_vendor_bulk(five, k, &v);
        check(v.ok && v.outs == 4 && v.bulk_out[3] == 5 && v.more_outs
              && v.bulk_in == 0,
              "vendor bulk: five OUTs not cut to four and said");
    }

    /* An endpoint before any interface belongs to none. */
    {
        uint8_t early[9 + 7 + sizeof(rtl_wifi) - 9];

        memcpy(early, rtl_wifi, 9);
        memcpy(early + 9, rtl_wifi + AT_RTL_OUT2, 7);
        memcpy(early + 16, rtl_wifi + 9, sizeof(rtl_wifi) - 9);
        early[16 + (AT_RTL_OUT2 - 9) + 2] = 0x06;
        usb_decode_vendor_bulk(early, sizeof(early), &v);
        check(v.ok && v.outs == 2 && v.bulk_out[0] == 2 && v.bulk_out[1] == 6,
              "vendor bulk: an endpoint before the interface taken");
    }
}

int main(void)
{
    struct usb_config got;
    uint8_t longer[sizeof(qemu_mouse) + 1];

    /* 1. QEMU's mouse: everything the driver needs to read it. */
    got = decode(qemu_mouse, sizeof(qemu_mouse));
    check(got.kind == USB_CONFIG_BOOT_MOUSE,
          "QEMU's mouse is not a boot mouse");
    check(got.configuration == 1, "QEMU's mouse: configuration value");
    check(got.interface == 0, "QEMU's mouse: interface number");
    check(got.endpoint == 1, "QEMU's mouse: endpoint number");
    check(got.packet == 4, "QEMU's mouse: packet size");
    check(got.extra == 0, "QEMU's mouse: additional transactions");
    check(got.interval == 7, "QEMU's mouse: interval");

    /*
     * 2. A keyboard first and a mouse second - HID 1.11's own example - and
     *    **the keyboard is what this reads**, since 22 September.
     *
     *    It used to be the mouse: a keyboard was walked past as something
     *    the driver had no use for. The ThinkCentre M700 is what changed it.
     *    Its Apple keyboard declares a boot keyboard and then a second HID
     *    interface for its media keys, so the driver took the second and
     *    called the machine's only keyboard "a mouse" - on a machine with no
     *    PS/2 port, which is to say with no other keyboard at all.
     */
    got = decode(hid_example, sizeof(hid_example));
    check(got.kind == USB_CONFIG_BOOT_KEYBOARD,
          "HID 1.11's example: the keyboard in front of the mouse was not "
          "found");
    check(got.interface == 0 && got.endpoint == 1,
          "HID 1.11's example: the keyboard's own interface and endpoint are "
          "0 and 1; the mouse behind it is 1 and 2");
    check(got.packet == 8 && got.interval == 10,
          "HID 1.11's example: packet size or interval");
    check(got.hid_subclass == 1 && got.hid_protocol == 1,
          "HID 1.11's example: the first HID interface is its keyboard");

    /* 3. The keyboard alone, which is what most keyboards are. */
    {
        uint8_t keyboard[34];

        memcpy(keyboard, hid_example, sizeof(keyboard));
        keyboard[2] = sizeof(keyboard);
        keyboard[4] = 1;
        got = decode(keyboard, sizeof(keyboard));
        check(got.kind == USB_CONFIG_BOOT_KEYBOARD,
              "a keyboard on its own was not read as one");
        check(got.hid_subclass == 1 && got.hid_protocol == 1,
              "a keyboard alone: its subclass and protocol");
    }

    /* 3b. An Xbox 360 controller: its gamepad interface and its IN, and the
     *     descriptor of type 21h between them not taken for HID's. */
    {
        uint8_t copy[sizeof(xbox360)];

        got = decode(xbox360, sizeof(xbox360));
        check(got.kind == USB_CONFIG_XBOX360 && got.interface == 0
              && got.endpoint == 1 && got.packet == 32 && got.interval == 4
              && got.report_length == 0,
              "an Xbox 360 controller was not its interface 0 with IN 1, 32 "
              "bytes every 4");

        memcpy(copy, xbox360, sizeof(copy));
        copy[AT_PAD_PROTOCOL] = 0x03;       /* a headset's, not a pad's */
        got = decode(copy, sizeof(copy));
        check(got.kind == USB_CONFIG_NEITHER,
              "an Xbox 360 interface of protocol 03h, a headset's, was "
              "taken for the pad");

        memcpy(copy, xbox360, sizeof(copy));
        copy[AT_PAD_IN] = 0x01;             /* the IN endpoint made OUT */
        got = decode(copy, sizeof(copy));
        check(got.kind != USB_CONFIG_XBOX360,
              "a pad with only OUT endpoints was taken for one to read");
    }

    /* 3c. An Xbox One pad: both interrupt endpoints, whichever comes first,
     *     and not the audio interface's isochronous ones. */
    {
        uint8_t copy[sizeof(xboxone)];

        got = decode(xboxone, sizeof(xboxone));
        check(got.kind == USB_CONFIG_XBOXONE && got.interface == 0
              && got.endpoint == 2 && got.packet == 64 && got.interval == 4
              && got.out_endpoint == 2 && got.out_packet == 64
              && got.out_interval == 4,
              "an Xbox One pad was not interface 0 with IN 2 and OUT 2, 64 "
              "bytes every 4");

        memcpy(copy, xboxone, sizeof(copy));
        copy[AT_ONE_OUT] = 0x81;            /* its OUT made a second IN */
        got = decode(copy, sizeof(copy));
        check(got.kind != USB_CONFIG_XBOXONE,
              "an Xbox One pad with no interrupt OUT was taken for one - the "
              "host could never tell it to start");
    }

    /* 4. A stick: SCSI over Bulk-Only, bulk IN 1 and OUT 2, 512 bytes. */
    got = decode(stick, sizeof(stick));
    check(is_stick(got, 1, 2, 512, 512, 0, 0),
          "a high-speed stick is not Bulk-Only with IN 1 and OUT 2 of 512");
    check(got.configuration == 1 && got.storage_interface == 0,
          "a stick: configuration value or interface number");
    check(got.storage_subclass == 0x06 && got.storage_protocol == 0x50,
          "a stick: its subclass and protocol");

    /* ...and QEMU's at SuperSpeed, each companion's burst its endpoint's. */
    check(is_stick(decode(superspeed_stick, sizeof(superspeed_stick)),
                   1, 2, 1024, 1024, 15, 15),
          "QEMU's SuperSpeed stick is not 1024-byte endpoints with bursts "
          "of 15");

    {
        uint8_t bursts[sizeof(superspeed_stick)];

        memcpy(bursts, superspeed_stick, sizeof(bursts));
        bursts[AT_IN_BURST] = 3;
        bursts[AT_OUT_BURST] = 7;
        check(is_stick(decode(bursts, sizeof(bursts)), 1, 2, 1024, 1024, 3, 7),
              "a companion's burst was given to the other endpoint");

        bursts[AT_OUT_BURST] = 16;
        got = decode(bursts, sizeof(bursts));
        check(got.kind == USB_CONFIG_STORAGE_OTHER && no_stick(got),
              "a burst of 16 was kept for a controller");
    }

    /* OUT before IN: each is still its own direction's. */
    {
        uint8_t swapped[sizeof(stick)];

        memcpy(swapped, stick, AT_STICK_IN);
        memcpy(swapped + AT_STICK_IN, stick + AT_STICK_OUT, 7);
        memcpy(swapped + AT_STICK_OUT, stick + AT_STICK_IN, 7);
        check(is_stick(decode(swapped, sizeof(swapped)), 1, 2, 512, 512, 0, 0),
              "a stick with its OUT endpoint first had its directions mixed up");
    }

    /* Mass storage this cannot speak to: said to be that, with no endpoints. */
    got = stick_with(AT_STICK_IFACE + 7, 0x62);
    check(got.kind == USB_CONFIG_STORAGE_OTHER && got.storage_protocol == 0x62
          && no_stick(got),
          "USB Attached SCSI (62h) was taken for Bulk-Only");
    check(stick_with(AT_STICK_IFACE + 6, 0x00).kind == USB_CONFIG_STORAGE_OTHER,
          "a subclass of 00h was taken for SCSI transparent");
    check(stick_with(AT_STICK_IFACE + 3, 1).kind == USB_CONFIG_STORAGE_OTHER,
          "a stick at alternate setting 1 was taken");
    check(stick_with(AT_STICK_IN + 3, 0x03).kind == USB_CONFIG_STORAGE_OTHER,
          "an interrupt endpoint was taken for bulk IN");
    check(stick_with(AT_STICK_OUT + 2, 0x80).kind == USB_CONFIG_STORAGE_OTHER,
          "endpoint 0 was taken for bulk OUT");
    check(stick_with(AT_STICK_OUT + 2, 0x82).kind == USB_CONFIG_STORAGE_OTHER,
          "two IN endpoints were taken for an IN and an OUT");
    check(stick_with(AT_STICK_IN + 5, 0x00).kind == USB_CONFIG_STORAGE_OTHER,
          "a bulk endpoint with a packet size of 0 was taken");

    /* A keyboard first and a stick behind it: the stick is what is used. */
    {
        uint8_t both[34 + sizeof(stick) - 9];

        memcpy(both, hid_example, 34);
        memcpy(both + 34, stick + 9, sizeof(stick) - 9);
        both[2] = sizeof(both);
        both[4] = 2;
        both[34 + 2] = 1;                   /* the stick is interface 1 */
        got = decode(both, sizeof(both));
        check(got.kind == USB_CONFIG_BOOT_KEYBOARD,
              "a keyboard with a stick behind it: the keyboard is what this "
              "reads now, as it is for a mouse with one behind it - a "
              "configuration yields one device, and the first interface that "
              "yields anything settles it");
    }

    /* QEMU's mouse with a stick behind it: the mouse is taken, and the
     * stick's fields are left empty rather than half-filled. */
    {
        uint8_t mouse_first[sizeof(qemu_mouse) + sizeof(stick) - 9];

        memcpy(mouse_first, qemu_mouse, sizeof(qemu_mouse));
        memcpy(mouse_first + sizeof(qemu_mouse), stick + 9, sizeof(stick) - 9);
        mouse_first[2] = sizeof(mouse_first);
        mouse_first[4] = 2;
        mouse_first[sizeof(qemu_mouse) + 2] = 1;
        got = decode(mouse_first, sizeof(mouse_first));
        check(got.kind == USB_CONFIG_BOOT_MOUSE && no_stick(got),
              "a mouse with a stick behind it was not taken as the mouse");
    }

    /* Neither HID nor mass storage: a hub's interface, class 09h. */
    {
        uint8_t hub[sizeof(stick)];

        memcpy(hub, stick, sizeof(hub));
        hub[AT_STICK_IFACE + 5] = 0x09;
        hub[AT_STICK_IFACE + 6] = 0x00;
        hub[AT_STICK_IFACE + 7] = 0x00;
        check(decode(hub, sizeof(hub)).kind == USB_CONFIG_NEITHER,
              "a hub's interface was taken for HID or mass storage");
    }

    /* 5. Lengths a device can get wrong, each of which must end the walk. */
    check(mouse_with(AT_IFACE, 0).kind == USB_CONFIG_MALFORMED,
          "a descriptor of length 0 was walked");
    check(mouse_with(AT_IFACE, 1).kind == USB_CONFIG_MALFORMED,
          "a descriptor of length 1 was walked");
    check(mouse_with(AT_EP, 0x20).kind == USB_CONFIG_MALFORMED,
          "a descriptor running past the end was walked");
    check(decode(qemu_mouse, sizeof(qemu_mouse) - 1).kind
          == USB_CONFIG_MALFORMED,
          "a total longer than what arrived was believed");
    check(mouse_with(2, 30).kind == USB_CONFIG_MALFORMED,
          "a total that cuts the endpoint in half was walked");
    check(mouse_with(2, 8).kind == USB_CONFIG_MALFORMED,
          "a total shorter than the configuration itself was believed");
    check(decode(qemu_mouse, 8).kind == USB_CONFIG_MALFORMED,
          "eight bytes were read as a configuration");
    check(decode(NULL, 34).kind == USB_CONFIG_MALFORMED,
          "no bytes at all were read as a configuration");
    check(mouse_with(1, 0x01).kind == USB_CONFIG_MALFORMED,
          "a device descriptor was read as a configuration");

    /* More arrived than the total: the total is what is read. */
    memcpy(longer, qemu_mouse, sizeof(qemu_mouse));
    longer[sizeof(qemu_mouse)] = 0;
    check(decode(longer, sizeof(longer)).kind == USB_CONFIG_BOOT_MOUSE,
          "a byte after the total was walked as a descriptor");

    /* 6. A mouse interface this cannot read. */
    check(mouse_with(AT_EP + 2, 0x01).kind == USB_CONFIG_HID_OTHER,
          "an OUT endpoint was taken for the mouse's reports");
    check(mouse_with(AT_EP + 3, 0x02).kind == USB_CONFIG_HID_OTHER,
          "a bulk endpoint was taken for the mouse's reports");
    check(mouse_with(AT_EP + 2, 0x80).kind == USB_CONFIG_HID_OTHER,
          "endpoint 0 was taken for the mouse's reports");
    check(mouse_with(AT_EP + 4, 0x00).kind == USB_CONFIG_HID_OTHER,
          "an endpoint with no packet size was taken");
    check(mouse_with(AT_IFACE + 3, 1).kind == USB_CONFIG_HID_OTHER,
          "a mouse at alternate setting 1 was taken");
    check(mouse_with(AT_IFACE + 7, 0).kind == USB_CONFIG_HID_OTHER,
          "a HID interface with no protocol was taken for a mouse");

    /* 7. High speed's extra transactions: the size is bits 10:0 alone. */
    got = mouse_with(AT_EP + 5, 0x08);
    check(got.kind == USB_CONFIG_BOOT_MOUSE && got.packet == 4
          && got.extra == 1,
          "wMaxPacketSize 0x0804 is not 4 bytes with one extra transaction");

    /*
     * 8. How long the Report descriptor is, from the *mouse's* own HID
     *    descriptor, since a mouse is the only thing here that reads one.
     *
     *    A keyboard's is not read at all and the length comes back 0: a boot
     *    keyboard's report is fixed at eight bytes by the specification
     *    (HID 1.11 B.1), so there is nothing to work out and nothing to get
     *    wrong. HID 1.11's own example is a keyboard and a mouse, and what
     *    this now reads from it is the keyboard - so the 0x32 that used to
     *    be checked here has moved to the mouse-only descriptor above.
     */
    got = decode(qemu_mouse, sizeof(qemu_mouse));
    check(got.report_length == 52, "QEMU's mouse: its Report descriptor's length");
    got = decode(hid_example, sizeof(hid_example));
    check(got.report_length == 0,
          "HID 1.11's example: a boot keyboard has no Report descriptor to "
          "read, and its length did not come back 0");

    /* 9. Report descriptors: where the buttons, X and Y are. */
    {
        static const uint8_t long_item[] = { 0xfe, 0x02, 0xf0, 0x11, 0x22 };
        static const uint8_t id_zero[] = { 0x85, 0x00 };
        static const uint8_t pop[] = { 0xb4 };
        static const uint8_t five_pushes[] = { 0xa4, 0xa4, 0xa4, 0xa4, 0xa4 };
        static const uint8_t moved[] = { 0x01, 0x00, 0x03, 0x00, 0xfe, 0xff,
                                         0x00 };
        uint8_t buf[128];
        struct usb_mouse_report r;
        unsigned n;

        check(laid_out(layout(e10_mouse, sizeof(e10_mouse)),
                       0, 3, 0, 8, 8, 16, 8, 24),
              "HID 1.11 E.10: not three buttons, then X and Y a byte each");
        check(laid_out(layout(qemu_report, sizeof(qemu_report)),
                       0, 5, 0, 8, 8, 16, 8, 32),
              "QEMU's mouse: not five buttons, padding, X, Y and a wheel");

        r = layout(sixteen_buttons, sizeof(sixteen_buttons));
        check(laid_out(r, 0, 16, 0, 16, 16, 32, 16, 56),
              "sixteen buttons: X and Y not after two bytes of buttons, 16 "
              "bits each");

        /* Left held, 3 to the right, 2 up, the wheel still. */
        check(usb_report_field(moved, sizeof(moved), r.buttons_at, 3, false)
              == 1
              && usb_report_field(moved, sizeof(moved), r.x_at, r.x_bits,
                                  r.x_signed) == 3
              && usb_report_field(moved, sizeof(moved), r.y_at, r.y_bits,
                                  r.y_signed) == -2,
              "sixteen buttons: a report read by its layout is not the left "
              "button, 3 right and 2 up");

        /*
         * **The wheel** (`roadmap.md` 5zv), Generic Desktop 0x38: QEMU's
         * mouse has one a byte wide after X and Y, the sixteen-button mouse
         * one after its two sixteen-bit axes, and E.10's three-button mouse
         * none at all - and a notch towards the person reads as -1.
         */
        r = layout(qemu_report, sizeof(qemu_report));
        check(r.wheel_at == 24 && r.wheel_bits == 8 && r.wheel_signed,
              "QEMU's mouse: its wheel is not the signed byte after X and Y");
        r = layout(sixteen_buttons, sizeof(sixteen_buttons));
        check(r.wheel_at == 48 && r.wheel_bits == 8 && r.wheel_signed,
              "sixteen buttons: its wheel is not the byte after the axes");
        check(usb_report_field(moved, sizeof(moved), r.wheel_at, r.wheel_bits,
                               r.wheel_signed) == 0,
              "sixteen buttons: a report with the wheel still read a notch");
        {
            static const uint8_t turned[] = { 0x00, 0x00, 0x00, 0x00, 0x00,
                                              0x00, 0xff };

            check(usb_report_field(turned, sizeof(turned), r.wheel_at,
                                   r.wheel_bits, r.wheel_signed) == -1,
                  "sixteen buttons: a notch towards the person is not -1");
        }
        check(layout(e10_mouse, sizeof(e10_mouse)).wheel_bits == 0,
              "HID 1.11 E.10: a mouse with no wheel was given one");

        /* 5.8: signed because the Logical Minimum is negative - E.10's -127
         * in one byte - and unsigned when that minimum is made 0. */
        r = layout(e10_mouse, sizeof(e10_mouse));
        check(r.x_signed && r.y_signed,
              "HID 1.11 E.10: X and Y from a Logical Minimum of -127 are not "
              "signed");
        memcpy(buf, e10_mouse, sizeof(e10_mouse));
        buf[E10_LOGICAL_MIN] = 0x00;
        r = layout(buf, sizeof(e10_mouse));
        check(r.ok && !r.x_signed && !r.y_signed,
              "X and Y from a Logical Minimum of 0 were taken as signed");

        check(laid_out(layout(with_id, sizeof(with_id)),
                       1, 3, 0, 8, 8, 16, 8, 24),
              "a mouse as Report ID 1 beside a consumer control as ID 2");
        check(laid_out(layout(keyboard_then_mouse, sizeof(keyboard_then_mouse)),
                       2, 5, 0, 8, 8, 16, 8, 44),
              "a keyboard as Report ID 1 and the mouse as ID 2, with four-byte "
              "usages and a Push and a Pop");

        /* Absolute X and Y: a tablet, which the pointer takes from no driver. */
        memcpy(buf, e10_mouse, sizeof(e10_mouse));
        buf[E10_INPUT_XY] = 0x02;
        check(!layout(buf, sizeof(e10_mouse)).ok,
              "absolute X and Y were taken for a mouse");

        /* X and Y 33 bits wide. */
        memcpy(buf, e10_mouse, sizeof(e10_mouse));
        buf[E10_SIZE_XY] = 33;
        check(!layout(buf, sizeof(e10_mouse)).ok,
              "X and Y wider than 32 bits were taken");

        /* The Usage Page after the usages and before the Input: the page in
         * force at the Main item is theirs (6.2.2.8). */
        memcpy(buf, e10_mouse, sizeof(e10_mouse));
        memcpy(buf + E10_PAGE_XY, e10_mouse + E10_PAGE_XY + 2, 4);
        memcpy(buf + E10_PAGE_XY + 4, e10_mouse + E10_PAGE_XY, 2);
        check(laid_out(layout(buf, sizeof(e10_mouse)), 0, 3, 0, 8, 8, 16, 8,
                       24),
              "a Usage Page given after X and Y's usages was not theirs");

        /* E.10 cut after its last Input's prefix. The byte after the cut is
         * still in the array, so a walk that read it would find X and Y. */
        check(!layout(e10_mouse, E10_INPUT_XY).ok,
              "an item whose data runs past the descriptor's end was read");

        n = before_e10(buf, long_item, sizeof(long_item));
        check(laid_out(layout(buf, n), 0, 3, 0, 8, 8, 16, 8, 24),
              "a long item in front of E.10 was not stepped over");

        n = before_e10(buf, id_zero, sizeof(id_zero));
        check(!layout(buf, n).ok, "Report ID 0, which is reserved, was taken");

        n = before_e10(buf, pop, sizeof(pop));
        check(!layout(buf, n).ok, "a Pop with nothing pushed was taken");

        n = before_e10(buf, five_pushes, sizeof(five_pushes));
        check(!layout(buf, n).ok, "a Push five deep was taken");

        check(!layout(NULL, 10).ok && !layout(e10_mouse, 0).ok,
              "no descriptor at all was read as a mouse");
    }

    /* 10. Fields: across bytes, signed and not, and past the end. */
    {
        static const uint8_t bits[] = { 0xf0, 0xff, 0x78, 0x56, 0x34, 0x12 };

        check(usb_report_field(bits, sizeof(bits), 4, 12, false) == 0xfff
              && usb_report_field(bits, sizeof(bits), 4, 12, true) == -1,
              "a twelve-bit field across two bytes");
        check(usb_report_field(bits, sizeof(bits), 16, 32, false)
              == 0x12345678,
              "a 32-bit field, least significant byte first");
        check(usb_report_field(bits, sizeof(bits), 3, 1, false) == 0
              && usb_report_field(bits, sizeof(bits), 4, 1, false) == 1,
              "bit 3 of 0xf0 is not 0, or bit 4 not 1");
        check(usb_report_field(bits, sizeof(bits), 44, 8, false) == 0,
              "a field running past the report's end was read");
        check(usb_report_field(bits, sizeof(bits), 0, 0, false) == 0
              && usb_report_field(bits, sizeof(bits), 0, 33, false) == 0,
              "a field of 0 or of 33 bits was read");
    }

    /* 11. A USB Ethernet adapter, CDC-ECM, and what it may get wrong. */
    {
        struct usb_ecm ecm;
        struct usb_config got;
        uint8_t buf[sizeof(rtl8153_ecm)];
        uint8_t mac[6] = { 1, 2, 3, 4, 5, 6 };

        usb_decode_ecm(rtl8153_ecm, sizeof(rtl8153_ecm), &ecm);
        check(ecm.ok, "the RTL8153's ECM configuration was not an adapter");
        check(ecm.configuration == 2,
              "the RTL8153's ECM configuration: its value");
        check(ecm.control == 0 && ecm.data == 1,
              "the RTL8153: its Communications and Data interfaces");
        check(ecm.data_alternate == 1,
              "the RTL8153: the Data setting with the endpoints is not 1");
        check(ecm.mac_string == 3 && ecm.max_segment == 1514,
              "the RTL8153: its MAC string and largest frame");
        check(ecm.notify == 3 && ecm.notify_packet == 16
              && ecm.notify_interval == 8,
              "the RTL8153: its notification endpoint");
        check(ecm.bulk_in == 1 && ecm.bulk_out == 2
              && ecm.bulk_in_packet == 1024 && ecm.bulk_out_packet == 1024,
              "the RTL8153: its bulk endpoints");
        check(ecm.bulk_in_burst == 3 && ecm.bulk_out_burst == 3,
              "the RTL8153: its bulk endpoints' bursts");

        /* Nothing else in it is a mouse, a pad or a stick, so the driver
         * goes on to ask whether it is an adapter. */
        got = decode(rtl8153_ecm, sizeof(rtl8153_ecm));
        check(got.kind == USB_CONFIG_NEITHER && got.first_class == 2
              && got.first_subclass == 6 && got.interfaces == 3,
              "the RTL8153's ECM configuration as anything but an adapter");

        /* Its first configuration, Realtek's own: said, and not taken. */
        got = decode(rtl8153_vendor, sizeof(rtl8153_vendor));
        check(got.kind == USB_CONFIG_NEITHER && got.first_class == 0xff
              && got.first_subclass == 0xff && got.first_protocol == 0
              && got.interfaces == 1,
              "the RTL8153's vendor configuration: its class");
        usb_decode_ecm(rtl8153_vendor, sizeof(rtl8153_vendor), &ecm);
        check(!ecm.ok, "the RTL8153's vendor configuration was an adapter");

        /* The Data interface first and the Communications one after it,
         * which nothing forbids: the Union still names it. */
        memcpy(buf, rtl8153_ecm, 9);
        memcpy(buf + 9, rtl8153_ecm + AT_DATA_ONE,
               sizeof(rtl8153_ecm) - AT_DATA_ONE);
        memcpy(buf + 9 + sizeof(rtl8153_ecm) - AT_DATA_ONE, rtl8153_ecm + 9,
               AT_DATA_ONE - 9);
        usb_decode_ecm(buf, sizeof(buf), &ecm);
        check(ecm.ok && ecm.data == 1 && ecm.data_alternate == 1
              && ecm.bulk_in == 1 && ecm.bulk_out == 2,
              "the Data interface ahead of the Communications one was missed");

        /* Only setting 0 of the Data interface, the one with no endpoints. */
        memcpy(buf, rtl8153_ecm, AT_DATA_ONE + 9);
        buf[2] = (uint8_t)(AT_DATA_ONE + 9);
        buf[3] = 0;
        usb_decode_ecm(buf, AT_DATA_ONE + 9, &ecm);
        check(!ecm.ok, "an adapter with only the setting that has no "
                       "endpoints was taken");

        /* A setting with a bulk IN alone, then one with both: the answer
         * is the second setting's pair, not the first's IN kept over. */
        {
            static const uint8_t half[] = {
                0x09, 0x04, 0x01, 0x01, 0x01, 0x0a, 0x00, 0x00, 0x00,
                0x07, 0x05, 0x85, 0x02, 0x00, 0x04, 0x00,
            };
            uint8_t longer[sizeof(rtl8153_ecm) + sizeof(half)];
            unsigned n = AT_DATA_ONE + 9u;

            memcpy(longer, rtl8153_ecm, n);
            memcpy(longer + n, half, sizeof(half));
            memcpy(longer + n + sizeof(half), rtl8153_ecm + n,
                   sizeof(rtl8153_ecm) - n);
            longer[2] = (uint8_t)sizeof(longer);
            longer[n + sizeof(half) + 3u] = 2;      /* the whole one is 2 */

            usb_decode_ecm(longer, sizeof(longer), &ecm);
            check(ecm.ok && ecm.data_alternate == 2 && ecm.bulk_in == 1
                  && ecm.bulk_out == 2,
                  "a setting with half the endpoints lent the next one its "
                  "bulk IN");
        }

        check(!ecm_with(AT_UNION_CONTROL, 5).ok,
              "a Union that says interface 5 controls was taken");
        check(!ecm_with(AT_UNION_DATA, 2).ok,
              "a Union naming a Data interface that is not there was taken");
        check(!ecm_with(AT_ETHERNET_TYPE, 0x10).ok,
              "an adapter with no Ethernet Networking descriptor was taken");
        check(!ecm_with(AT_MAC_STRING, 0).ok,
              "an iMACAddress of zero, which ECM 5.4 forbids, was taken");
        check(!ecm_with(AT_DATA_CLASS, 0xff).ok,
              "a Data setting of the wrong class was taken");
        check(!ecm_with(AT_ECM_IN_BURST, 16).ok,
              "a burst of sixteen, which no controller can be given, was "
              "taken");
        check(!ecm_with(18, 0).ok,
              "a descriptor of length zero in an adapter was walked");

        usb_decode_ecm(rtl8153_ecm, sizeof(rtl8153_ecm) - 1u, &ecm);
        check(!ecm.ok, "an adapter's configuration one byte short was read");
        usb_decode_ecm(NULL, 98, &ecm);
        check(!ecm.ok, "no configuration at all was an adapter");

        /* Its MAC address, out of string 3. */
        check(usb_decode_mac(rtl8153_mac, sizeof(rtl8153_mac), mac)
              && mac[0] == 0x00 && mac[1] == 0xe0 && mac[2] == 0x4c
              && mac[3] == 0x68 && mac[4] == 0x02 && mac[5] == 0x86,
              "the RTL8153's MAC address is not 00:e0:4c:68:02:86");
        check(mac_with(6, 'e'), "a lower-case hex digit was refused");
        check(!mac_with(6, 'G'), "a G was taken for a hex digit");
        check(!mac_with(7, 1), "a character past U+00FF was taken");
        check(!mac_with(0, 24), "eleven characters were taken for a MAC");
        check(!mac_with(1, 4), "a descriptor that is not a string was taken");

        memset(mac, 0x5a, sizeof(mac));
        check(!mac_with(25, '-') && mac[0] == 0x5a && mac[5] == 0x5a,
              "a MAC that failed on its last digit changed the answer");
        check(!usb_decode_mac(rtl8153_mac, sizeof(rtl8153_mac) - 1u, mac),
              "a MAC string one byte short was read");
    }

    /*
     * **What an adapter says on its interrupt endpoint** (CDC 1.2 6.3): the
     * link, its speed, and every way the eight-byte header can be wrong.
     */
    {
        static const uint8_t up[] = {
            0xA1, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00,
        };
        static const uint8_t down[] = {
            0xA1, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00,
        };
        /* A gigabit link, both ways: 1000000000 is 0x3B9ACA00. */
        static const uint8_t speed[] = {
            0xA1, 0x2A, 0x00, 0x00, 0x01, 0x00, 0x08, 0x00,
            0x00, 0xCA, 0x9A, 0x3B, 0x00, 0xCA, 0x9A, 0x3B,
        };
        static const uint8_t rndis[] = {
            0xA1, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        };
        struct usb_notify note;
        uint8_t bad[16];

        usb_decode_notify(up, sizeof(up), &note);
        check(note.kind == USB_NOTIFY_CONNECTION && note.up
              && note.length == 8u,
              "NETWORK_CONNECTION with wValue 1 is not a link that is up");

        usb_decode_notify(down, sizeof(down), &note);
        check(note.kind == USB_NOTIFY_CONNECTION && !note.up,
              "NETWORK_CONNECTION with wValue 0 is not a link that is down");

        usb_decode_notify(speed, sizeof(speed), &note);
        check(note.kind == USB_NOTIFY_SPEED
              && note.upstream == 1000000000u
              && note.downstream == 1000000000u && note.length == 16u,
              "CONNECTION_SPEED_CHANGE did not read two gigabit rates");

        /*
         * **Two notifications in one transfer**: `length` is what the first
         * one takes, so the caller can step to the next. A transfer that
         * carries more than one is allowed and QEMU's adapter does it.
         */
        usb_decode_notify(speed, sizeof(speed) + 8u, &note);
        check(note.kind == USB_NOTIFY_SPEED && note.length == 16u,
              "a notification in a longer buffer did not say its own length");

        usb_decode_notify(rndis, sizeof(rndis), &note);
        check(note.kind == USB_NOTIFY_OTHER && note.code == 0x01,
              "RNDIS's RESPONSE_AVAILABLE was not named by its code - the "
              "endpoint is the same one, and which the device sends is "
              "which configuration it was put in");

        usb_decode_notify(up, 7u, &note);
        check(note.kind == USB_NOTIFY_MALFORMED,
              "a notification a byte short of its header was read");

        memcpy(bad, up, sizeof(up));
        bad[0] = 0x21;
        usb_decode_notify(bad, sizeof(up), &note);
        check(note.kind == USB_NOTIFY_MALFORMED,
              "a header that is not A1h - device to host, class, interface - "
              "was read");

        memcpy(bad, speed, sizeof(speed));
        usb_decode_notify(bad, sizeof(speed) - 1u, &note);
        check(note.kind == USB_NOTIFY_MALFORMED,
              "a speed notification one byte short of its eight was read");

        memcpy(bad, up, sizeof(up));
        bad[6] = 0xFF;
        bad[7] = 0xFF;
        usb_decode_notify(bad, sizeof(up), &note);
        check(note.kind == USB_NOTIFY_MALFORMED,
              "a wLength of 65535 in an eight-byte notification was read");

        memset(bad, 0, sizeof(bad));
        memcpy(bad, up, sizeof(up));
        bad[6] = 4u;
        usb_decode_notify(bad, sizeof(up) + 4u, &note);
        check(note.kind == USB_NOTIFY_OTHER && note.length == 12u,
              "NETWORK_CONNECTION with four bytes after it is not the "
              "notification CDC 6.3.1 describes, which carries none");

        memcpy(bad, speed, sizeof(speed));
        bad[6] = 0u;
        bad[7] = 0u;
        usb_decode_notify(bad, sizeof(speed), &note);
        check(note.kind == USB_NOTIFY_OTHER,
              "CONNECTION_SPEED_CHANGE with no rates after it was read as a "
              "speed");

        usb_decode_notify(NULL, 8u, &note);
        check(note.kind == USB_NOTIFY_MALFORMED,
              "no notification at all was read");
    }

    /*
     * **A boot keyboard's reports**, HID 1.11 B.1: a byte of modifiers, a
     * reserved byte and six usages in no particular order. What comes out is
     * the *change* against the report before, in evdev's codes.
     */
    {
        struct usb_key_change out[16];
        uint8_t now[8] = { 0 }, was[8] = { 0 };
        unsigned n;

        /* The letters, against the usage page. A wrong entry here is a key
         * that types the wrong character, which nothing else would catch. */
        check(usb_decode_key(0x04) == 30 && usb_decode_key(0x1D) == 44,
              "a and z are not KEY_A and KEY_Z");
        check(usb_decode_key(0x1E) == 2 && usb_decode_key(0x27) == 11,
              "1 and 0 are not KEY_1 and KEY_0");
        check(usb_decode_key(0x28) == 28 && usb_decode_key(0x29) == 1
              && usb_decode_key(0x2A) == 14 && usb_decode_key(0x2B) == 15
              && usb_decode_key(0x2C) == 57,
              "Enter, Escape, Backspace, Tab and Space are not 28, 1, 14, "
              "15 and 57");
        check(usb_decode_key(0x3A) == 59 && usb_decode_key(0x45) == 88,
              "F1 and F12 are not KEY_F1 and KEY_F12");
        check(usb_decode_key(0x4F) == 106 && usb_decode_key(0x50) == 105
              && usb_decode_key(0x51) == 108 && usb_decode_key(0x52) == 103,
              "the arrows are not right, left, down, up");
        check(usb_decode_key(0x53) == 69 && usb_decode_key(0x62) == 82
              && usb_decode_key(0x63) == 83,
              "Num Lock and the keypad's 0 and . are not 69, 82 and 83");
        check(usb_decode_key(0xE0) == 29 && usb_decode_key(0xE1) == 42
              && usb_decode_key(0xE3) == 125 && usb_decode_key(0xE6) == 100,
              "the modifiers are not control, shift, the GUI key and right "
              "alt");
        check(usb_decode_key(0x00) == 0 && usb_decode_key(0x01) == 0
              && usb_decode_key(0xFF) == 0 && usb_decode_key(0x9A) == 0,
              "a usage with no entry gave a key");

        /* 'a' pressed, against nothing before it. */
        now[2] = 0x04;
        n = usb_decode_keys(now, 8, NULL, 0, out, 16);
        check(n == 1 && out[0].code == 30 && out[0].down,
              "the first report with 'a' in it is not one press of KEY_A");

        /* Held: the same report again says nothing. */
        memcpy(was, now, 8);
        n = usb_decode_keys(now, 8, was, 8, out, 16);
        check(n == 0, "a key held sent a second press - a keyboard sends its "
                      "whole state every report, and what the system wants "
                      "is the change");

        /* 'b' as well, in the second slot. */
        now[3] = 0x05;
        n = usb_decode_keys(now, 8, was, 8, out, 16);
        check(n == 1 && out[0].code == 48 && out[0].down,
              "a second key down was not one press of KEY_B");

        /* And a keyboard free to move a held key into another slot: 'a'
         * into the second, 'b' into the first, and nothing changed. */
        memcpy(was, now, 8);
        now[2] = 0x05;
        now[3] = 0x04;
        n = usb_decode_keys(now, 8, was, 8, out, 16);
        check(n == 0, "a held key moved from one slot to another was read as "
                      "a release and a press");

        /* Both let go. */
        memcpy(was, now, 8);
        now[2] = 0;
        now[3] = 0;
        n = usb_decode_keys(now, 8, was, 8, out, 16);
        check(n == 2 && !out[0].down && !out[1].down
              && ((out[0].code == 30 && out[1].code == 48)
                  || (out[0].code == 48 && out[1].code == 30)),
              "letting both keys go was not two releases");

        /* Shift down, and up, which are bits rather than slots. */
        memset(was, 0, 8);
        memset(now, 0, 8);
        now[0] = 0x02;
        n = usb_decode_keys(now, 8, was, 8, out, 16);
        check(n == 1 && out[0].code == 42 && out[0].down,
              "left shift down was not one press of KEY_LEFTSHIFT");

        memcpy(was, now, 8);
        now[0] = 0;
        n = usb_decode_keys(now, 8, was, 8, out, 16);
        check(n == 1 && out[0].code == 42 && !out[0].down,
              "left shift up was not one release");

        /* Rollover: six slots of 01h say nothing about which keys are down,
         * and a modifier in the same report still counts. */
        memset(was, 0, 8);
        was[2] = 0x04;
        memset(now, 0x01, 8);
        now[0] = 0x01;                  /* left control, and rollover */
        now[1] = 0;
        n = usb_decode_keys(now, 8, was, 8, out, 16);
        check(n == 1 && out[0].code == 29 && out[0].down,
              "a rollover report was read as keys; its six slots are all "
              "ErrorRollOver and say nothing about what is down");

        /* A report shorter than eight bytes is not a boot report. */
        check(usb_decode_keys(now, 7, was, 8, out, 16) == 0,
              "a report of seven bytes was read");
        check(usb_decode_keys(NULL, 8, was, 8, out, 16) == 0,
              "no report at all was read");

        /* And room for fewer changes than there are: what fits, no more. */
        memset(was, 0, 8);
        memset(now, 0, 8);
        now[2] = 0x04;
        now[3] = 0x05;
        now[4] = 0x06;
        n = usb_decode_keys(now, 8, was, 8, out, 2);
        check(n == 2, "three presses into room for two did not stop at two");
    }


    /*
     * **A keyboard's media keys** (`usb.md` 9e): its second interface's
     * Report descriptor, read for the Consumer page - as an array of
     * usages, which most keyboards send, and as a bit for each key - and
     * Apple's Fn; then reports against what is held.
     */
    {
        /* The array kind, as a Logitech or Dell keyboard declares it: Report
         * ID 2, one 16-bit usage from 0 to 23Ch (HUT 1.4 15). */
        static const uint8_t arrayed[] = {
            0x05, 0x0C, 0x09, 0x01, 0xA1, 0x01, 0x85, 0x02,
            0x19, 0x00, 0x2A, 0x3C, 0x02, 0x15, 0x00, 0x26, 0x3C, 0x02,
            0x75, 0x10, 0x95, 0x01, 0x81, 0x00, 0xC0,
        };
        /* The bit kind, with a system control before it under ID 1 and
         * Apple's Fn after the keys under ID 3. */
        static const uint8_t bits[] = {
            0x05, 0x01, 0x09, 0x80, 0xA1, 0x01, 0x85, 0x01,
            0x19, 0x81, 0x29, 0x83, 0x15, 0x00, 0x25, 0x01,
            0x75, 0x01, 0x95, 0x03, 0x81, 0x02, 0x95, 0x05, 0x81, 0x01, 0xC0,
            0x05, 0x0C, 0x09, 0x01, 0xA1, 0x01, 0x85, 0x03,
            0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x03,
            0x09, 0xE2, 0x09, 0xE9, 0x09, 0xEA, 0x81, 0x02,
            0x95, 0x04, 0x81, 0x01,
            0x06, 0xFF, 0x00, 0x09, 0x03, 0x95, 0x01, 0x81, 0x02, 0xC0,
        };
        static const uint8_t broken[] = { 0x05, 0x0C, 0x85, 0x00, 0xC0 };
        static struct usb_media_report layout;
        struct usb_media_held held;
        struct usb_key_change ch[8];
        uint8_t r[3];
        unsigned n;

        usb_decode_media_report(arrayed, sizeof(arrayed), &layout);
        check(layout.ok && layout.ids && layout.narrays == 1 && layout.nkeys == 0,
              "a Consumer array under an ID was not laid out");
        check(layout.arrays[0].id == 2 && layout.arrays[0].bits == 16
              && layout.arrays[0].usage_max == 0x23C,
              "the Consumer array's ID, size or range is wrong");

        memset(&held, 0, sizeof(held));
        r[0] = 2; r[1] = 0xE9; r[2] = 0x00;
        n = usb_decode_media_changes(&layout, r, 3, &held, ch, 8);
        check(n == 1 && ch[0].code == 115 && ch[0].down == 1,
              "Volume Increment did not go down as evdev's 115");
        n = usb_decode_media_changes(&layout, r, 3, &held, ch, 8);
        check(n == 0, "Volume Increment held was sent again");
        r[1] = 0xE2;
        n = usb_decode_media_changes(&layout, r, 3, &held, ch, 8);
        check(n == 2 && ch[0].code == 115 && ch[0].down == 0
              && ch[1].code == 113 && ch[1].down == 1,
              "one key for another was not an up and a down");
        r[1] = 0x00;
        n = usb_decode_media_changes(&layout, r, 3, &held, ch, 8);
        check(n == 1 && ch[0].code == 113 && ch[0].down == 0 && held.n == 0,
              "nothing down did not let Mute go");
        r[1] = 0x30;                    /* Power: not a key read here */
        n = usb_decode_media_changes(&layout, r, 3, &held, ch, 8);
        check(n == 0, "a Consumer usage this does not read was sent");
        check(held.unknown == 0x30, "a usage with no key was not kept to be named");
        held.unknown = 0;
        r[1] = 0x6F; r[2] = 0x00;       /* Display Brightness Increment */
        n = usb_decode_media_changes(&layout, r, 3, &held, ch, 8);
        check(n == 1 && ch[0].code == 225 && held.unknown == 0,
              "brightness up was not evdev's 225");
        r[1] = 0x21; r[2] = 0x02;       /* AC Search, 0x221 */
        n = usb_decode_media_changes(&layout, r, 3, &held, ch, 8);
        check(n == 2 && ch[1].code == 217, "AC Search was not evdev's 217");
        r[1] = 0x00; r[2] = 0x00;
        (void)usb_decode_media_changes(&layout, r, 3, &held, ch, 8);
        r[0] = 5; r[1] = 0xE9;
        n = usb_decode_media_changes(&layout, r, 3, &held, ch, 8);
        check(n == 0, "a report under another ID was read as the array's");

        usb_decode_media_report(bits, sizeof(bits), &layout);
        check(layout.ok && layout.nkeys == 3 && layout.narrays == 0,
              "three Consumer bits were not laid out");
        check(layout.keys[0].id == 3 && layout.keys[0].at == 0
              && layout.keys[0].code == 113 && layout.keys[1].at == 1
              && layout.keys[1].code == 115 && layout.keys[2].code == 114,
              "the Consumer bits' places or codes are wrong");
        check(layout.fn && layout.fn_id == 3 && layout.fn_at == 7,
              "Apple's Fn was not found after the keys");

        memset(&held, 0, sizeof(held));
        r[0] = 3; r[1] = 0x06;          /* Volume Increment and Decrement */
        n = usb_decode_media_changes(&layout, r, 2, &held, ch, 8);
        check(n == 2 && ch[0].code == 115 && ch[1].code == 114,
              "two Consumer bits did not go down together");
        r[0] = 1; r[1] = 0x01;          /* the system control's report */
        n = usb_decode_media_changes(&layout, r, 2, &held, ch, 8);
        check(n == 0 && held.n == 2,
              "a report under the system control's ID let the volume go");
        r[0] = 3; r[1] = 0x80;          /* Fn, and the keys up */
        n = usb_decode_media_changes(&layout, r, 2, &held, ch, 8);
        check(n == 2 && ch[0].down == 0 && ch[1].down == 0 && held.fn,
              "Fn held with the keys let go was not read");
        r[1] = 0x00;
        (void)usb_decode_media_changes(&layout, r, 2, &held, ch, 8);
        check(!held.fn, "Fn let go was not read");

        usb_decode_media_report(broken, sizeof(broken), &layout);
        check(!layout.ok, "Report ID 0 was not refused");
        usb_decode_media_report(qemu_report, sizeof(qemu_report), &layout);
        check(!layout.ok, "a mouse was read as media keys");

        check(usb_decode_apple_fkey(68) == 113 && usb_decode_apple_fkey(87) == 114
              && usb_decode_apple_fkey(88) == 115 && usb_decode_apple_fkey(66) == 164
              && usb_decode_apple_fkey(65) == 165 && usb_decode_apple_fkey(67) == 163,
              "an Apple top-row key is not the media key printed on it");
        check(usb_decode_apple_fkey(59) == 0 && usb_decode_apple_fkey(30) == 0,
              "F1 or A was taken for a media key");
    }

    /* And the interfaces: a keyboard's boot interface and its second. */
    {
        static const uint8_t two[] = {
            0x09, 0x02, 0x3B, 0x00, 0x02, 0x01, 0x00, 0xA0, 0x32,
            0x09, 0x04, 0x00, 0x00, 0x01, 0x03, 0x01, 0x01, 0x00,
            0x09, 0x21, 0x11, 0x01, 0x00, 0x01, 0x22, 0x41, 0x00,
            0x07, 0x05, 0x81, 0x03, 0x08, 0x00, 0x0A,
            0x09, 0x04, 0x01, 0x00, 0x01, 0x03, 0x00, 0x00, 0x00,
            0x09, 0x21, 0x11, 0x01, 0x00, 0x01, 0x22, 0x19, 0x00,
            0x07, 0x05, 0x82, 0x03, 0x04, 0x00, 0x0A,
        };
        struct usb_hid_interface hid[4];
        unsigned n = usb_decode_hid_interfaces(two, sizeof(two), hid, 4);

        check(n == 2, "a keyboard's two HID interfaces were not both found");
        check(n == 2 && hid[0].interface == 0 && hid[0].protocol == 1
              && hid[0].endpoint == 1 && hid[0].report_length == 0x41,
              "the boot interface's endpoint or Report length is wrong");
        check(n == 2 && hid[1].interface == 1 && hid[1].protocol == 0
              && hid[1].endpoint == 2 && hid[1].packet == 4
              && hid[1].report_length == 0x19,
              "the second interface's endpoint or Report length is wrong");
        check(usb_decode_hid_interfaces(two, sizeof(two) - 1, hid, 4) == 0,
              "a configuration longer than what arrived was walked");
    }

    test_vendor_bulk();

    if (fails == 0) {
        printf("PASS: %d checks on USB configuration and report descriptors "
               "(QEMU's mouse, HID 1.11's examples, a sixteen-button mouse, "
               "Report IDs, sticks at high speed and SuperSpeed, an Ethernet "
               "adapter's two configurations, its MAC address and what it "
               "says on its interrupt endpoint, a Wi-Fi dongle's vendor bulk "
               "endpoints, a boot keyboard's reports "
               "against the one before, a keyboard's media keys and its two "
               "interfaces, and the lengths a device can get "
               "wrong).\n",
               checks);
        return 0;
    }

    printf("FAIL: %d of %d checks on USB configuration and report "
           "descriptors.\n", fails, checks + fails);
    return 1;
}
