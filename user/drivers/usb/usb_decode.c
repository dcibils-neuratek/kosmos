/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A configuration descriptor, walked. `usb_decode.h` says what for.
 *
 * Every layout here is the USB 2.0 specification's, with its table beside it,
 * and the class, subclass and protocol numbers are HID 1.11's, the Mass
 * Storage Class's and the Communications Device Class's. The SuperSpeed Endpoint Companion's layout is from xHCI
 * 1.2, whose Debug Capability declares one.
 *
 * **One device, one use.** A mouse is taken as soon as its endpoint is found;
 * failing that a stick, and failing that what the line says about the rest.
 *
 * **The walk.** A configuration descriptor is followed by every interface,
 * endpoint and class descriptor of that configuration, one after another,
 * each opening with its own length and type (9.4.3, 9.5). So the walk steps
 * by each descriptor's `bLength` - which is the device's to set. A zero would
 * be a walk that never moves and a large one a walk past the buffer, and both
 * are refused, as is a total longer than what arrived.
 *
 * **Alternate setting 0 only.** It is the setting an interface is in once its
 * configuration is chosen (9.6.5), and choosing another is `SET_INTERFACE` -
 * so an endpoint under any other setting is one the device would not be
 * using. **An Ethernet adapter is the exception**, and has a walk of its own
 * below: its frames are only ever under another setting, which the driver
 * has to select (`usb_decode_ecm`).
 */

#include <stddef.h>
#include <string.h>

#include "usb_decode.h"

/* Table 9-5. */
#define DESC_CONFIGURATION  2u
#define DESC_INTERFACE      4u
#define DESC_ENDPOINT       5u

/* Table 9-10. */
#define CONFIG_LENGTH       9u
#define CONFIG_TOTAL        2u          /* wTotalLength, two bytes */
#define CONFIG_VALUE        5u          /* bConfigurationValue */

/* Table 9-12. */
#define IFACE_LENGTH        9u
#define IFACE_NUMBER        2u
#define IFACE_ALTERNATE     3u
#define IFACE_CLASS         5u
#define IFACE_SUBCLASS      6u
#define IFACE_PROTOCOL      7u

/* Table 9-13. */
#define EP_LENGTH           7u
#define EP_ADDRESS          2u          /* 7: IN; 3:0: the number */
#define EP_ATTRIBUTES       3u          /* 1:0: the transfer type */
#define EP_PACKET           4u          /* wMaxPacketSize, two bytes */
#define EP_INTERVAL         6u
#define EP_IN               0x80u
#define EP_NUMBER           0x0Fu
#define EP_TYPE             0x03u
#define EP_BULK             0x02u
#define EP_INTERRUPT        0x03u
#define EP_PACKET_SIZE      0x7FFu      /* wMaxPacketSize 10:0 */

/* xHCI 1.2 Table 7-37: a SuperSpeed Endpoint Companion, right after its
 * endpoint - its length, its type, and bMaxBurst, 0 to 15. */
#define DESC_COMPANION      0x30u
#define COMPANION_LENGTH    6u
#define COMPANION_BURST     2u
#define BURST_MOST          15u

/* Bulk-Only Transport 1.0, Table 4.5, and the Mass Storage Specification
 * Overview 1.4, Tables 1 and 2: the class, SCSI transparent, Bulk-Only. */
#define CLASS_STORAGE       0x08u
#define SUBCLASS_SCSI       0x06u
#define PROTOCOL_BULK_ONLY  0x50u

/* HID 1.11, 4.1 to 4.3: the class, the boot subclass, the mouse protocol. */
/*
 * An Xbox 360 controller's gamepad interface: Microsoft's own, not HID
 * (`pad_decode.h`). Its other interfaces - 5Dh/03h for a headset, FDh/13h
 * for its security handshake - are not the pad and are passed over. Between
 * the interface and its endpoints it carries a descriptor of type 21h, which
 * is HID's number and not HID's descriptor, so nothing here reads it.
 */
#define CLASS_VENDOR        0xFFu
#define SUBCLASS_XBOX360    0x5Du
#define PROTOCOL_XBOX360    0x01u

/*
 * And an Xbox One or Series pad's: FFh, 47h, D0h - the numbers Linux's
 * `xpad` matches, 71 and 208. The same class serves the pad's audio on
 * another interface, whose endpoints are isochronous; the pad is the one
 * with an interrupt IN *and* an interrupt OUT, both needed, since the host
 * has to send it a power-on message before it reports anything.
 */
#define SUBCLASS_XBOXONE    0x47u
#define PROTOCOL_XBOXONE    0xD0u

#define CLASS_HID           3u
#define SUBCLASS_BOOT       1u
#define PROTOCOL_KEYBOARD   1u
#define PROTOCOL_MOUSE      2u

/* HID 1.11 6.2.1: the HID descriptor, and in it each class descriptor's type
 * and length, three bytes to an entry - the Report descriptor's among them. */
#define DESC_HID            0x21u
#define DESC_REPORT         0x22u
#define HID_LENGTH          9u
#define HID_COUNT           5u          /* bNumDescriptors */
#define HID_ENTRIES         6u          /* bDescriptorType, wDescriptorLength */

/* The stick's fields, for every answer that is not BULK_ONLY. */
static void forget_stick(struct usb_config *out)
{
    out->storage_interface = 0;
    out->bulk_in = out->bulk_out = 0;
    out->bulk_in_packet = out->bulk_out_packet = 0;
    out->bulk_in_burst = out->bulk_out_burst = 0;
}

/* Whether the stick interface being walked has both of its endpoints. */
static bool has_both(const struct usb_config *out)
{
    return out->bulk_in != 0 && out->bulk_out != 0;
}

void usb_decode_config(const uint8_t *bytes, unsigned length,
                       struct usb_config *out)
{
    unsigned total, at;
    bool hid = false, in_mouse = false, in_pad = false, in_one = false;
    bool in_keyboard = false;
    bool storage = false, in_stick = false, stick_found = false;
    unsigned last_bulk = 0;             /* 1 IN, 2 OUT: the endpoint just read */

    out->kind = USB_CONFIG_MALFORMED;
    out->configuration = 0;
    out->hid_subclass = 0;
    out->hid_protocol = 0;
    out->interface = 0;
    out->endpoint = 0;
    out->packet = 0;
    out->extra = 0;
    out->interval = 0;
    out->report_length = 0;
    out->out_endpoint = 0;
    out->out_packet = 0;
    out->out_interval = 0;
    out->storage_subclass = 0;
    out->storage_protocol = 0;
    out->first_class = 0;
    out->first_subclass = 0;
    out->first_protocol = 0;
    out->interfaces = 0;
    forget_stick(out);

    if (bytes == NULL || length < CONFIG_LENGTH
        || bytes[0] < CONFIG_LENGTH || bytes[1] != DESC_CONFIGURATION) {
        return;
    }

    total = bytes[CONFIG_TOTAL] | (unsigned)bytes[CONFIG_TOTAL + 1u] << 8;

    /* What the device said it would send, and no more than arrived. */
    if (total < CONFIG_LENGTH || total > length) {
        return;
    }

    out->configuration = bytes[CONFIG_VALUE];

    for (at = 0; at < total; at += bytes[at]) {
        const uint8_t *d = bytes + at;

        if (total - at < 2u || d[0] < 2u || d[0] > total - at) {
            out->kind = USB_CONFIG_MALFORMED;
            return;
        }

        if (d[1] == DESC_INTERFACE && d[0] >= IFACE_LENGTH) {
            bool is_hid = d[IFACE_CLASS] == CLASS_HID;

            /* What the line says of a device nothing here reads. */
            if (out->interfaces == 0) {
                out->first_class = d[IFACE_CLASS];
                out->first_subclass = d[IFACE_SUBCLASS];
                out->first_protocol = d[IFACE_PROTOCOL];
            }

            if (out->interfaces < 255u) {
                out->interfaces++;
            }

            /* The interface before this one ends here, companions and all:
             * if it was a stick with both endpoints, it is the stick. */
            if (in_stick && has_both(out)) {
                stick_found = true;
            }

            if (is_hid && !hid) {
                hid = true;
                out->hid_subclass = d[IFACE_SUBCLASS];
                out->hid_protocol = d[IFACE_PROTOCOL];
            }

            in_mouse = is_hid && d[IFACE_ALTERNATE] == 0
                    && d[IFACE_SUBCLASS] == SUBCLASS_BOOT
                    && d[IFACE_PROTOCOL] == PROTOCOL_MOUSE;

            if (in_mouse) {
                out->interface = d[IFACE_NUMBER];
                out->report_length = 0;
            }

            /*
             * **A boot keyboard**, the same three fields with protocol 1
             * (HID 1.11 4.3). It is how a keyboard is typed on before an
             * operating system loads, so every keyboard has one, and its
             * report is fixed - eight bytes, no Report descriptor to read
             * (B.1).
             *
             * **Found before a mouse, because a keyboard is often both.**
             * The Apple keyboard on the ThinkCentre M700 declares a boot
             * keyboard and then a second HID interface for its system and
             * media keys, and this driver took the second one and called the
             * machine's only keyboard "a mouse": `read as a boot mouse,
             * because its Report descriptor lays out no relative X and Y`.
             * The interfaces are walked in order and the first that yields
             * a device wins, so a keyboard's own interface - which comes
             * first on every keyboard there is - now settles it.
             */
            in_keyboard = is_hid && d[IFACE_ALTERNATE] == 0
                       && d[IFACE_SUBCLASS] == SUBCLASS_BOOT
                       && d[IFACE_PROTOCOL] == PROTOCOL_KEYBOARD;

            if (in_keyboard) {
                out->interface = d[IFACE_NUMBER];
                out->report_length = 0;
            }

            in_pad = d[IFACE_CLASS] == CLASS_VENDOR && d[IFACE_ALTERNATE] == 0
                  && d[IFACE_SUBCLASS] == SUBCLASS_XBOX360
                  && d[IFACE_PROTOCOL] == PROTOCOL_XBOX360;

            if (in_pad) {
                out->interface = d[IFACE_NUMBER];
                out->report_length = 0;
            }

            in_one = d[IFACE_CLASS] == CLASS_VENDOR && d[IFACE_ALTERNATE] == 0
                  && d[IFACE_SUBCLASS] == SUBCLASS_XBOXONE
                  && d[IFACE_PROTOCOL] == PROTOCOL_XBOXONE;

            /* Each such interface starts with neither endpoint found. */
            if (in_one) {
                out->interface = d[IFACE_NUMBER];
                out->endpoint = 0;
                out->out_endpoint = 0;
            }

            /*
             * **A stick's interface**: mass storage, SCSI, Bulk-Only, at
             * alternate setting 0. Its endpoints start afresh with each such
             * interface until one has had both.
             */
            if (d[IFACE_CLASS] == CLASS_STORAGE && !storage) {
                storage = true;
                out->storage_subclass = d[IFACE_SUBCLASS];
                out->storage_protocol = d[IFACE_PROTOCOL];
            }

            in_stick = !stick_found && d[IFACE_CLASS] == CLASS_STORAGE
                    && d[IFACE_ALTERNATE] == 0
                    && d[IFACE_SUBCLASS] == SUBCLASS_SCSI
                    && d[IFACE_PROTOCOL] == PROTOCOL_BULK_ONLY;

            if (in_stick) {
                forget_stick(out);
                out->storage_interface = d[IFACE_NUMBER];
            }

            last_bulk = 0;
        } else if (d[1] == DESC_HID && d[0] >= HID_LENGTH && in_mouse) {
            unsigned k;

            /* Between the interface and its endpoints (HID 1.11 7.1), so it
             * is the mouse's own; a keyboard's before it was reset above. */
            for (k = 0; k < d[HID_COUNT] && HID_ENTRIES + 3u * (k + 1u) <= d[0];
                 k++) {
                const uint8_t *entry = d + HID_ENTRIES + 3u * k;

                if (entry[0] == DESC_REPORT) {
                    out->report_length =
                        (uint16_t)(entry[1] | (unsigned)entry[2] << 8);
                    break;
                }
            }
        } else if (d[1] == DESC_ENDPOINT && d[0] >= EP_LENGTH && in_stick) {
            unsigned packet = d[EP_PACKET] | (unsigned)d[EP_PACKET + 1u] << 8;
            uint8_t number = (uint8_t)(d[EP_ADDRESS] & EP_NUMBER);

            last_bulk = 0;

            /* A bulk endpoint, not endpoint 0, with a packet size: the first
             * of each direction (Bulk-Only 1.0 4.4). */
            if ((d[EP_ATTRIBUTES] & EP_TYPE) == EP_BULK && number != 0
                && (packet & EP_PACKET_SIZE) != 0) {
                if ((d[EP_ADDRESS] & EP_IN) != 0 && out->bulk_in == 0) {
                    out->bulk_in = number;
                    out->bulk_in_packet = (uint16_t)(packet & EP_PACKET_SIZE);
                    last_bulk = 1;
                } else if ((d[EP_ADDRESS] & EP_IN) == 0 && out->bulk_out == 0) {
                    out->bulk_out = number;
                    out->bulk_out_packet = (uint16_t)(packet & EP_PACKET_SIZE);
                    last_bulk = 2;
                }
            }
        } else if (d[1] == DESC_COMPANION && d[0] >= COMPANION_LENGTH
                   && in_stick && last_bulk != 0) {
            /*
             * The burst of the endpoint just before it. Past fifteen is no
             * burst a controller can be given, so that endpoint is dropped,
             * and the interface is not a stick this can speak to.
             */
            if (d[COMPANION_BURST] > BURST_MOST) {
                if (last_bulk == 1) {
                    out->bulk_in = 0;
                } else {
                    out->bulk_out = 0;
                }
            } else if (last_bulk == 1) {
                out->bulk_in_burst = d[COMPANION_BURST];
            } else {
                out->bulk_out_burst = d[COMPANION_BURST];
            }

            last_bulk = 0;
        } else if (d[1] == DESC_ENDPOINT && d[0] >= EP_LENGTH && in_one) {
            unsigned packet = d[EP_PACKET] | (unsigned)d[EP_PACKET + 1u] << 8;
            uint8_t number = (uint8_t)(d[EP_ADDRESS] & EP_NUMBER);

            /* The first interrupt endpoint each way; with both, the pad. */
            if ((d[EP_ATTRIBUTES] & EP_TYPE) == EP_INTERRUPT && number != 0
                && (packet & 0x7FFu) != 0) {
                if ((d[EP_ADDRESS] & EP_IN) != 0 && out->endpoint == 0) {
                    out->endpoint = number;
                    out->packet = (uint16_t)(packet & 0x7FFu);
                    out->extra = (uint8_t)((packet >> 11) & 0x3u);
                    out->interval = d[EP_INTERVAL];
                } else if ((d[EP_ADDRESS] & EP_IN) == 0
                           && out->out_endpoint == 0) {
                    out->out_endpoint = number;
                    out->out_packet = (uint16_t)(packet & 0x7FFu);
                    out->out_interval = d[EP_INTERVAL];
                }
            }

            if (out->endpoint != 0 && out->out_endpoint != 0) {
                out->kind = USB_CONFIG_XBOXONE;
                forget_stick(out);
                return;
            }
        } else if (d[1] == DESC_ENDPOINT && d[0] >= EP_LENGTH
                   && (in_mouse || in_pad || in_keyboard)) {
            unsigned packet = d[EP_PACKET] | (unsigned)d[EP_PACKET + 1u] << 8;

            /* The first interrupt IN: the pad's OUT, for its lights and
             * its rumble, is not read and not needed. */
            if ((d[EP_ADDRESS] & EP_IN) != 0
                && (d[EP_ADDRESS] & EP_NUMBER) != 0
                && (d[EP_ATTRIBUTES] & EP_TYPE) == EP_INTERRUPT
                && (packet & 0x7FFu) != 0) {
                out->kind = in_keyboard ? USB_CONFIG_BOOT_KEYBOARD
                          : in_pad ? USB_CONFIG_XBOX360
                          : USB_CONFIG_BOOT_MOUSE;
                out->endpoint = (uint8_t)(d[EP_ADDRESS] & EP_NUMBER);
                out->packet = (uint16_t)(packet & 0x7FFu);
                out->extra = (uint8_t)((packet >> 11) & 0x3u);
                out->interval = d[EP_INTERVAL];
                forget_stick(out);
                return;
            }
        }
    }

    /* The last interface ends with the configuration. */
    if (stick_found || (in_stick && has_both(out))) {
        out->kind = USB_CONFIG_BULK_ONLY;
        return;
    }

    forget_stick(out);

    if (storage) {
        out->kind = USB_CONFIG_STORAGE_OTHER;
    } else {
        out->kind = hid ? USB_CONFIG_HID_OTHER : USB_CONFIG_NEITHER;
    }
}

/* ------------------------------------------------------- USB Ethernet */

/*
 * **The Communications Device Class's Ethernet Control Model.**
 *
 * The layouts are the USB-IF's: *Class Definitions for Communications
 * Devices* 1.2 (CDC) for the class numbers and the functional descriptors,
 * and its *Subclass Specification for Ethernet Control Model Devices* 1.2
 * (ECM) for what an Ethernet adapter carries. Nothing here comes from any
 * vendor's driver, which is the point of it (`roadmap.md` 5m).
 *
 * An ECM function is two interfaces, and neither is enough alone:
 *
 *   a **Communications** interface, class 02h subclass 06h (CDC Table 4, ECM
 *   Table 1), whose class-specific part carries a Union functional
 *   descriptor naming the Data interface (CDC 5.2.3.2), an Ethernet
 *   Networking one with the MAC address's string and the largest frame
 *   (ECM 5.4), and an interrupt IN for its notifications;
 *
 *   a **Data** interface, class 0Ah (CDC Table 6), whose **alternate setting
 *   0 has no endpoints**. Frames move only once the host selects a setting
 *   that has a bulk IN and a bulk OUT (ECM 3.3) - so this walks every
 *   setting, where `usb_decode_config` reads setting 0 alone, and says which
 *   one to select.
 *
 * Two passes over one walk, because the Data interface is known only once
 * the Union has named it - and the Union lives in the Communications
 * interface, which nothing says has to come before the Data one.
 *
 * Refused rather than guessed: no Union, a Union whose controlling interface
 * is not the Communications one, no Ethernet Networking descriptor or a
 * short one, an iMACAddress of zero - which ECM 5.4 says it cannot be - and a
 * Data interface with no setting that has both bulk endpoints.
 */

/* CDC 1.2 Tables 4 and 6; ECM 1.2 Table 1. */
#define CLASS_COMM          0x02u
#define SUBCLASS_ECM        0x06u
#define CLASS_CDC_DATA      0x0Au

/* CDC 1.2 Tables 12 and 13. */
#define DESC_CS_INTERFACE   0x24u
#define CDC_UNION           0x06u
#define CDC_ETHERNET        0x0Fu

/* CDC 1.2 Table 16: bControlInterface, bSubordinateInterface0. */
#define UNION_LENGTH        5u
#define UNION_CONTROL       3u
#define UNION_FIRST         4u

/* ECM 1.2 Table 3. */
#define ETHERNET_LENGTH     13u
#define ETHERNET_MAC        3u          /* iMACAddress */
#define ETHERNET_SEGMENT    8u          /* wMaxSegmentSize, two bytes */

/* USB 2.0 Table 9-15, and ECM 5.4: twelve characters, UTF-16LE. */
#define DESC_STRING         3u
#define MAC_STRING_LENGTH   26u

void usb_decode_ecm(const uint8_t *bytes, unsigned length,
                    struct usb_ecm *out)
{
    unsigned total, at, last_bulk = 0;
    bool have_control = false, have_union = false, have_ethernet = false;
    bool in_control = false, in_data = false;
    uint8_t union_control = 0;

    memset(out, 0, sizeof(*out));

    if (bytes == NULL || length < CONFIG_LENGTH
        || bytes[0] < CONFIG_LENGTH || bytes[1] != DESC_CONFIGURATION) {
        return;
    }

    total = bytes[CONFIG_TOTAL] | (unsigned)bytes[CONFIG_TOTAL + 1u] << 8;

    if (total < CONFIG_LENGTH || total > length) {
        return;
    }

    /* The first pass: the Communications interface and what it carries. */
    for (at = 0; at < total; at += bytes[at]) {
        const uint8_t *d = bytes + at;

        if (total - at < 2u || d[0] < 2u || d[0] > total - at) {
            memset(out, 0, sizeof(*out));
            return;
        }

        if (d[1] == DESC_INTERFACE && d[0] >= IFACE_LENGTH) {
            /* The first such interface is the one; any other ends it. */
            in_control = !have_control
                      && d[IFACE_CLASS] == CLASS_COMM
                      && d[IFACE_SUBCLASS] == SUBCLASS_ECM
                      && d[IFACE_ALTERNATE] == 0;

            if (in_control) {
                have_control = true;
                out->control = d[IFACE_NUMBER];
            }
        } else if (d[1] == DESC_CS_INTERFACE && d[0] >= 3u && in_control) {
            if (d[2] == CDC_UNION && d[0] >= UNION_LENGTH && !have_union) {
                have_union = true;
                union_control = d[UNION_CONTROL];
                out->data = d[UNION_FIRST];
            } else if (d[2] == CDC_ETHERNET && d[0] >= ETHERNET_LENGTH
                       && !have_ethernet) {
                have_ethernet = true;
                out->mac_string = d[ETHERNET_MAC];
                out->max_segment = (uint16_t)(d[ETHERNET_SEGMENT]
                    | (unsigned)d[ETHERNET_SEGMENT + 1u] << 8);
            }
        } else if (d[1] == DESC_ENDPOINT && d[0] >= EP_LENGTH && in_control
                   && out->notify == 0) {
            unsigned packet = d[EP_PACKET] | (unsigned)d[EP_PACKET + 1u] << 8;

            if ((d[EP_ADDRESS] & EP_IN) != 0
                && (d[EP_ADDRESS] & EP_NUMBER) != 0
                && (d[EP_ATTRIBUTES] & EP_TYPE) == EP_INTERRUPT
                && (packet & EP_PACKET_SIZE) != 0) {
                out->notify = (uint8_t)(d[EP_ADDRESS] & EP_NUMBER);
                out->notify_packet = (uint16_t)(packet & EP_PACKET_SIZE);
                out->notify_interval = d[EP_INTERVAL];
            }
        }
    }

    if (!have_control || !have_union || union_control != out->control
        || !have_ethernet || out->mac_string == 0) {
        memset(out, 0, sizeof(*out));
        return;
    }

    /*
     * The second: the Data interface the Union named, setting by setting,
     * until one ends with both of its bulk endpoints. The walk's lengths
     * were all checked by the first.
     */
    for (at = 0; at < total; at += bytes[at]) {
        const uint8_t *d = bytes + at;

        if (d[1] == DESC_INTERFACE && d[0] >= IFACE_LENGTH) {
            if (in_data && out->bulk_in != 0 && out->bulk_out != 0) {
                break;
            }

            in_data = d[IFACE_NUMBER] == out->data
                   && d[IFACE_CLASS] == CLASS_CDC_DATA;

            if (in_data) {
                out->data_alternate = d[IFACE_ALTERNATE];
                out->bulk_in = out->bulk_out = 0;
                out->bulk_in_packet = out->bulk_out_packet = 0;
                out->bulk_in_burst = out->bulk_out_burst = 0;
            }

            last_bulk = 0;
        } else if (d[1] == DESC_ENDPOINT && d[0] >= EP_LENGTH && in_data) {
            unsigned packet = d[EP_PACKET] | (unsigned)d[EP_PACKET + 1u] << 8;
            uint8_t number = (uint8_t)(d[EP_ADDRESS] & EP_NUMBER);

            last_bulk = 0;

            if ((d[EP_ATTRIBUTES] & EP_TYPE) == EP_BULK && number != 0
                && (packet & EP_PACKET_SIZE) != 0) {
                if ((d[EP_ADDRESS] & EP_IN) != 0 && out->bulk_in == 0) {
                    out->bulk_in = number;
                    out->bulk_in_packet = (uint16_t)(packet & EP_PACKET_SIZE);
                    last_bulk = 1;
                } else if ((d[EP_ADDRESS] & EP_IN) == 0 && out->bulk_out == 0) {
                    out->bulk_out = number;
                    out->bulk_out_packet = (uint16_t)(packet & EP_PACKET_SIZE);
                    last_bulk = 2;
                }
            }
        } else if (d[1] == DESC_COMPANION && d[0] >= COMPANION_LENGTH
                   && in_data && last_bulk != 0) {
            /* As a stick's: past fifteen is no burst, and no endpoint. */
            if (d[COMPANION_BURST] > BURST_MOST) {
                if (last_bulk == 1) {
                    out->bulk_in = 0;
                } else {
                    out->bulk_out = 0;
                }
            } else if (last_bulk == 1) {
                out->bulk_in_burst = d[COMPANION_BURST];
            } else {
                out->bulk_out_burst = d[COMPANION_BURST];
            }

            last_bulk = 0;
        }
    }

    if (!in_data || out->bulk_in == 0 || out->bulk_out == 0) {
        memset(out, 0, sizeof(*out));
        return;
    }

    out->configuration = bytes[CONFIG_VALUE];
    out->ok = true;
}

/*
 * The MAC address out of its string descriptor (ECM 5.4): exactly twelve
 * UTF-16 characters, each a hex digit, the first the high nibble of the
 * first byte. ECM says 30h-39h and 41h-46h; a lower-case a to f is taken as
 * well, because refusing a working adapter over the case of its letters
 * would protect nothing.
 */
bool usb_decode_mac(const uint8_t *desc, unsigned length, uint8_t mac[6])
{
    uint8_t got[6];
    unsigned i;

    if (desc == NULL || length < MAC_STRING_LENGTH
        || desc[0] != MAC_STRING_LENGTH || desc[1] != DESC_STRING) {
        return false;
    }

    for (i = 0; i < 12u; i++) {
        unsigned lo = desc[2u + 2u * i], hi = desc[3u + 2u * i];
        unsigned nibble;

        if (hi != 0) {
            return false;
        }

        if (lo >= '0' && lo <= '9') {
            nibble = lo - '0';
        } else if (lo >= 'A' && lo <= 'F') {
            nibble = lo - 'A' + 10u;
        } else if (lo >= 'a' && lo <= 'f') {
            nibble = lo - 'a' + 10u;
        } else {
            return false;
        }

        if ((i & 1u) == 0) {
            got[i / 2u] = (uint8_t)(nibble << 4);
        } else {
            got[i / 2u] = (uint8_t)(got[i / 2u] | nibble);
        }
    }

    /* Only a whole address is an answer. */
    memcpy(mac, got, sizeof(got));
    return true;
}

/*
 * **What a keyboard usage means**, HID Usage Tables 1.12 section 10, the
 * Keyboard/Keypad page - into evdev's numbers, which is what every key in
 * this system is (`hal/keys.c`).
 *
 * **Written out rather than copied.** Linux has this table and so does every
 * other system; what is here is the usage page read against
 * `input-event-codes.h`, with each entry's name beside it, because a wrong
 * entry is a key that types the wrong letter and there is no way to see that
 * in a table of bare numbers.
 *
 * Only 04h to 65h and the eight modifiers. Past that are keys this system
 * has no name for - Power, Undo, the international and language keys - and a
 * usage with no entry is a key that does nothing rather than a key that does
 * something else.
 */
static const uint16_t keyboard_usages[] = {
    0, 0, 0, 0,                 /* 00-03: none, and the three errors */
    30, 48, 46, 32, 18, 33,     /* 04-09: a b c d e f */
    34, 35, 23, 36, 37, 38,     /* 0A-0F: g h i j k l */
    50, 49, 24, 25, 16, 19,     /* 10-15: m n o p q r */
    31, 20, 22, 47, 17, 45,     /* 16-1B: s t u v w x */
    21, 44,                     /* 1C-1D: y z */
    2, 3, 4, 5, 6,              /* 1E-22: 1 2 3 4 5 */
    7, 8, 9, 10, 11,            /* 23-27: 6 7 8 9 0 */
    28,                         /* 28: Enter */
    1,                          /* 29: Escape */
    14,                         /* 2A: Backspace */
    15,                         /* 2B: Tab */
    57,                         /* 2C: Space */
    12, 13,                     /* 2D-2E: - = */
    26, 27,                     /* 2F-30: [ ] */
    43, 43,                     /* 31-32: backslash, and non-US # beside it */
    39, 40, 41,                 /* 33-35: ; ' ` */
    51, 52, 53,                 /* 36-38: , . / */
    58,                         /* 39: Caps Lock */
    59, 60, 61, 62, 63, 64,     /* 3A-3F: F1 to F6 */
    65, 66, 67, 68, 87, 88,     /* 40-45: F7 to F12 */
    99,                         /* 46: Print Screen */
    70,                         /* 47: Scroll Lock */
    119,                        /* 48: Pause */
    110,                        /* 49: Insert */
    102,                        /* 4A: Home */
    104,                        /* 4B: Page Up */
    111,                        /* 4C: Delete */
    107,                        /* 4D: End */
    109,                        /* 4E: Page Down */
    106, 105, 108, 103,         /* 4F-52: Right Left Down Up */
    69,                         /* 53: Num Lock */
    98, 55, 74, 78, 96,         /* 54-58: keypad / * - + Enter */
    79, 80, 81,                 /* 59-5B: keypad 1 2 3 */
    75, 76, 77,                 /* 5C-5E: keypad 4 5 6 */
    71, 72, 73,                 /* 5F-61: keypad 7 8 9 */
    82, 83,                     /* 62-63: keypad 0 . */
    86,                         /* 64: the key beside the left shift */
    127,                        /* 65: Application, the menu key */
};

/*
 * The eight modifier bits, E0h to E7h (HID 1.11 8.3): control, shift and alt
 * on the left, then the left GUI key - which this system calls Super and
 * binds the launcher to - and the same four on the right.
 */
static const uint16_t keyboard_modifiers[8] = {
    29,     /* left control */
    42,     /* left shift */
    56,     /* left alt */
    125,    /* left GUI */
    97,     /* right control */
    54,     /* right shift */
    100,    /* right alt */
    126,    /* right GUI */
};

#define KEY_SLOTS       6u          /* HID 1.11 B.1: six usages a report */
#define KEY_REPORT      8u
#define KEY_MODIFIERS   0u
#define KEY_FIRST       2u
#define USAGE_ERRORS    4u          /* 00h none, 01h-03h the three errors */

uint16_t usb_decode_key(uint8_t usage)
{
    if (usage >= 0xE0u && usage <= 0xE7u) {
        return keyboard_modifiers[usage - 0xE0u];
    }

    if (usage < sizeof(keyboard_usages) / sizeof(keyboard_usages[0])) {
        return keyboard_usages[usage];
    }

    return 0;
}

/* Whether `usage` is among the six slots of `report`. */
static bool holds(const uint8_t *report, uint8_t usage)
{
    unsigned i;

    for (i = 0; i < KEY_SLOTS; i++) {
        if (report[KEY_FIRST + i] == usage) {
            return true;
        }
    }

    return false;
}

/* Every slot `ErrorRollOver`: more keys down than the keyboard can tell
 * apart, so its six slots say nothing about which. */
static bool rolled_over(const uint8_t *report)
{
    unsigned i;

    for (i = 0; i < KEY_SLOTS; i++) {
        if (report[KEY_FIRST + i] != 0x01u) {
            return false;
        }
    }

    return true;
}

static unsigned put(struct usb_key_change *out, unsigned max, unsigned at,
                    uint16_t code, bool down)
{
    if (code == 0 || at >= max) {
        return at;
    }

    out[at].code = code;
    out[at].down = down ? 1u : 0u;
    out[at].reserved = 0;
    return at + 1u;
}

unsigned usb_decode_keys(const uint8_t *now, unsigned length,
                         const uint8_t *before, unsigned before_length,
                         struct usb_key_change *out, unsigned max)
{
    static const uint8_t none[KEY_REPORT] = { 0 };
    unsigned at = 0, i;
    uint8_t was;

    if (now == NULL || out == NULL || length < KEY_REPORT) {
        return 0;
    }

    /* No report before this one - the keyboard has just been plugged in -
     * is every key up, which is what a keyboard's first report is against. */
    if (before == NULL || before_length < KEY_REPORT) {
        before = none;
    }

    was = before[KEY_MODIFIERS];

    for (i = 0; i < 8u; i++) {
        uint8_t bit = (uint8_t)(1u << i);

        if (((now[KEY_MODIFIERS] ^ was) & bit) != 0) {
            at = put(out, max, at, keyboard_modifiers[i],
                     (now[KEY_MODIFIERS] & bit) != 0);
        }
    }

    /*
     * The six slots, both ways round: a usage in this report and not the one
     * before went down, and one in that report and not this came up. The
     * slots are in no particular order, so each is looked for in the other
     * report rather than compared position by position - a keyboard is free
     * to move a held key from one slot to another and several do.
     */
    if (rolled_over(now)) {
        return at;
    }

    for (i = 0; i < KEY_SLOTS; i++) {
        uint8_t usage = now[KEY_FIRST + i];

        if (usage >= USAGE_ERRORS && !holds(before, usage)) {
            at = put(out, max, at, usb_decode_key(usage), true);
        }
    }

    if (rolled_over(before)) {
        return at;
    }

    for (i = 0; i < KEY_SLOTS; i++) {
        uint8_t usage = before[KEY_FIRST + i];

        if (usage >= USAGE_ERRORS && !holds(now, usage)) {
            at = put(out, max, at, usb_decode_key(usage), false);
        }
    }

    return at;
}

/*
 * **A notification off an Ethernet function's interrupt endpoint**, CDC 1.2
 * 6.3. Eight bytes of header and `wLength` after them.
 *
 * **The header's first byte is checked**, and it is the cheapest thing here
 * that says the endpoint is carrying what this expects: A1h is
 * device-to-host, class, interface (Table 15). An RNDIS function's
 * RESPONSE_AVAILABLE carries it too and is named by its code rather than
 * refused, because the endpoint is the same one and the difference is which
 * configuration the device was put in.
 *
 * **A length that does not fit is malformed rather than truncated.** The
 * bytes come from a transfer whose residue said how many arrived, so a
 * `wLength` past the end is a device saying one thing and sending another,
 * and reading what did arrive would be reading whatever the last
 * notification left in the page.
 */
#define NOTIFY_HEADER       8u
#define NOTIFY_REQUEST_TYPE 0xA1u
#define NOTIFY_CONNECTION   0x00u
#define NOTIFY_SPEED        0x2Au
#define NOTIFY_SPEED_DATA   8u

void usb_decode_notify(const uint8_t *bytes, unsigned length,
                       struct usb_notify *out)
{
    unsigned said;

    if (out == NULL) {
        return;
    }

    memset(out, 0, sizeof(*out));

    if (bytes == NULL || length < NOTIFY_HEADER
        || bytes[0] != NOTIFY_REQUEST_TYPE) {
        return;
    }

    said = (unsigned)bytes[6] | ((unsigned)bytes[7] << 8);

    if (said > length - NOTIFY_HEADER) {
        return;
    }

    out->code = bytes[1];
    out->length = NOTIFY_HEADER + said;

    if (bytes[1] == NOTIFY_CONNECTION && said == 0) {
        out->kind = USB_NOTIFY_CONNECTION;
        out->up = ((unsigned)bytes[2] | ((unsigned)bytes[3] << 8)) != 0;
    } else if (bytes[1] == NOTIFY_SPEED && said == NOTIFY_SPEED_DATA) {
        out->kind = USB_NOTIFY_SPEED;
        out->upstream = (uint32_t)bytes[8] | ((uint32_t)bytes[9] << 8)
                      | ((uint32_t)bytes[10] << 16)
                      | ((uint32_t)bytes[11] << 24);
        out->downstream = (uint32_t)bytes[12] | ((uint32_t)bytes[13] << 8)
                        | ((uint32_t)bytes[14] << 16)
                        | ((uint32_t)bytes[15] << 24);
    } else {
        out->kind = USB_NOTIFY_OTHER;
    }
}

/*
 * A mouse's Report descriptor, walked for its buttons and its movement.
 *
 * **Why it is read at all.** A boot mouse is asked for the boot protocol
 * (HID 1.11 7.2.6), whose report is fixed - a byte of buttons, a byte of X, a
 * byte of Y (B.2) - and QEMU's mouse honours the request. The ThinkPad's USB
 * mouse, a 04d9:fc38 "USB Gaming Mouse", took it without an error and went
 * on sending its own reports: moved right, the arrow went down, and up and
 * down did nothing. Byte 0 of its first report was 0, so no Report ID was in
 * front, and the likeliest layout is sixteen buttons in two bytes before X
 * and Y. Every other system reads the Report descriptor and does what it
 * says, which is what this is for.
 *
 * **Items** (6.2.2.2): a prefix of tag, type and size, then 0, 1, 2 or 4
 * bytes of data, low byte first. Long items (6.2.2.3) define nothing and are
 * stepped over. **Globals** (6.2.2.7) hold until changed - Usage Page, Report
 * Size, Report Count, Report ID - with Push and Pop keeping a stack of them.
 * **Locals** (6.2.2.8) - Usage, Usage Minimum and Maximum - belong to the next
 * Main item and end with it. A one- or two-byte usage is on the page in force
 * when the Main item is met; a four-byte one carries its own page in its high
 * half.
 *
 * **An Input item** (6.2.2.4) adds Report Size bits, Report Count times, to its
 * report. A constant one is padding and an array one names controls by index;
 * both are stepped over. A variable one takes its usages one to a field - the
 * last usage going on to any fields past them (6.2.2.8) - or Usage Minimum
 * upwards. X and Y are Generic Desktop's 0x30 and 0x31, and a button anything
 * on the Button page, 0x09: the numbers HID 1.11 E.10 encodes them with.
 *
 * **Signed or not** is the Logical Minimum's to say (5.8): negative, and the
 * field is two's complement; not, and it is unsigned. The Logical Minimum is
 * itself signed, in as many bytes as its item has.
 *
 * **Report IDs** (6.2.2.7): once one appears anywhere every report starts with
 * one, and the items after an ID belong to that report - so offsets are kept
 * for each ID, and the mouse is the first report with both X and Y. ID 0 is
 * reserved, and refused.
 *
 * **Refused rather than guessed**: an item whose data runs past the end, a Pop
 * with nothing pushed or a Push too deep, a report longer than 65535 bits,
 * and X or Y that is absolute or wider than 32 bits.
 */

/* 6.2.2.3: bTag 1111, bType 3, bSize 2. */
#define ITEM_LONG           0xFEu

/* 6.2.2.2: bType. */
#define ITEM_MAIN           0u
#define ITEM_GLOBAL         1u
#define ITEM_LOCAL          2u

/* 6.2.2.4: Input's tag, and its data bits 0 to 2. */
#define MAIN_INPUT          0x8u        /* 1000 00 nn */
#define INPUT_CONSTANT      0x1u
#define INPUT_VARIABLE      0x2u
#define INPUT_RELATIVE      0x4u

/* 6.2.2.7 */
#define GLOBAL_USAGE_PAGE   0x0u        /* 0000 01 nn */
#define GLOBAL_LOGICAL_MIN  0x1u        /* 0001 01 nn */
#define GLOBAL_LOGICAL_MAX  0x2u        /* 0010 01 nn */
#define GLOBAL_REPORT_SIZE  0x7u        /* 0111 01 nn */
#define GLOBAL_REPORT_ID    0x8u        /* 1000 01 nn */
#define GLOBAL_REPORT_COUNT 0x9u        /* 1001 01 nn */
#define GLOBAL_PUSH         0xAu        /* 1010 01 nn */
#define GLOBAL_POP          0xBu        /* 1011 01 nn */

/* 6.2.2.8 */
#define LOCAL_USAGE         0x0u        /* 0000 10 nn */
#define LOCAL_USAGE_MIN     0x1u        /* 0001 10 nn */
#define LOCAL_USAGE_MAX     0x2u        /* 0010 10 nn */

/* E.10's values: page in the high half, usage in the low. */
#define PAGE_BUTTON         0x0009u
#define USAGE_X             0x00010030u
#define USAGE_Y             0x00010031u
#define USAGE_WHEEL         0x00010038u

#define STACK_DEPTH         4u
#define USAGES_KEPT         16u
#define BUTTONS_KEPT        16u
#define REPORT_BITS_MOST    0xFFFFu

struct item_globals {
    uint32_t page;
    uint32_t size;
    uint32_t count;
    uint32_t id;
    int32_t  logical_min;
    int32_t  logical_max;
};

/* One report's Input fields so far: its length, and what was found in it. */
struct report_seen {
    uint32_t bits;
    uint32_t buttons_at;
    uint32_t buttons;
    uint32_t x_at;
    uint32_t y_at;
    uint32_t x_bits;
    uint32_t y_bits;
    bool     has_x;
    bool     has_y;
    bool     relative_x;
    bool     relative_y;
    bool     x_signed;
    bool     y_signed;
    uint32_t wheel_at;
    uint32_t wheel_bits;
    bool     wheel_signed;
};

/* A report ID is a byte. Static and cleared on every call, because 256 of
 * these would be most of a page of a server's stack. */
static struct report_seen seen[256];

/* An item's data as the signed number 5.8 makes it: two's complement in as
 * many bytes as the item has. */
static int32_t signed_of(uint32_t data, unsigned size)
{
    if (size == 1u && (data & 0x80u) != 0) {
        return (int32_t)data - 0x100;
    }

    if (size == 2u && (data & 0x8000u) != 0) {
        return (int32_t)data - 0x10000;
    }

    if (size == 4u && (data & 0x80000000u) != 0) {
        return -(int32_t)(~data) - 1;
    }

    return (int32_t)data;
}

/* A variable Input field's usage, taken as its Report Count went by. */
static void found_field(struct report_seen *s, uint32_t usage, uint32_t bit,
                        uint32_t size, bool relative, bool is_signed)
{
    if (usage == USAGE_X && !s->has_x && size <= 32u) {
        s->has_x = true;
        s->x_at = bit;
        s->x_bits = size;
        s->relative_x = relative;
        s->x_signed = is_signed;
    } else if (usage == USAGE_Y && !s->has_y && size <= 32u) {
        s->has_y = true;
        s->y_at = bit;
        s->y_bits = size;
        s->relative_y = relative;
        s->y_signed = is_signed;
    } else if (usage == USAGE_WHEEL && s->wheel_bits == 0 && relative
               && size >= 2u && size <= 32u) {
        /* The wheel, `roadmap.md` 5zv: relative, as a wheel always is, and
         * wide enough to carry a sign. */
        s->wheel_at = bit;
        s->wheel_bits = size;
        s->wheel_signed = is_signed;
    } else if ((usage >> 16) == PAGE_BUTTON && size == 1u) {
        if (s->buttons == 0) {
            s->buttons_at = bit;
        }

        /* In a row only: a button further on is some other control's. */
        if (s->buttons < BUTTONS_KEPT && bit == s->buttons_at + s->buttons) {
            s->buttons++;
        }
    }
}

/*
 * **One walk of a Report descriptor, for every reader of one** (HID 1.11
 * 6.2.2): the items read, the globals kept and pushed, the locals cleared at
 * every Main item, and each Input item handed to `input` with where it starts
 * in its report. The mouse's layout and the media keys' are two readers of
 * the same walk, so neither carries a copy of it.
 *
 * False for a descriptor this refuses: an item running past the end, a Pop
 * with nothing pushed or a Push too deep, Report ID 0 or past 255, a report
 * over 65535 bits. `uses_ids` says whether any Report ID appeared, and
 * `walk_bits` holds each report's length once the walk is done.
 */
struct hid_input {
    uint32_t id;
    uint32_t page;
    uint32_t size;
    uint32_t count;
    uint32_t flags;             /* the Input item's data: constant, variable... */
    int32_t  logical_min;
    int32_t  logical_max;
    uint32_t bit;               /* its first field, in its report after the ID */
    const uint32_t *usages;
    const bool *whole;
    unsigned nusages;
    bool     have_range;
    uint32_t usage_min;
    uint32_t usage_max;
    bool     min_whole;
};

static uint32_t walk_bits[256];

static bool hid_walk(const uint8_t *bytes, unsigned length,
                     void (*input)(const struct hid_input *in, void *ctx),
                     void *ctx, bool *uses_ids)
{
    struct item_globals g, stack[STACK_DEPTH];
    uint32_t usages[USAGES_KEPT];
    bool whole[USAGES_KEPT];
    uint32_t usage_min = 0, usage_max = 0;
    bool min_whole = false, have_min = false, have_max = false;
    unsigned depth = 0, nusages = 0, at = 0;

    memset(walk_bits, 0, sizeof(walk_bits));
    memset(&g, 0, sizeof(g));
    *uses_ids = false;

    if (bytes == NULL) {
        return false;
    }

    while (at < length) {
        uint8_t prefix = bytes[at];
        unsigned size, i;
        uint32_t data = 0;

        if (prefix == ITEM_LONG) {
            if (length - at < 3u || bytes[at + 1u] > length - at - 3u) {
                return false;
            }

            at += 3u + bytes[at + 1u];
            continue;
        }

        size = (prefix & 0x3u) == 0x3u ? 4u : (prefix & 0x3u);

        if (size > length - at - 1u) {
            return false;
        }

        for (i = 0; i < size; i++) {
            data |= (uint32_t)bytes[at + 1u + i] << (8u * i);
        }

        at += 1u + size;

        switch ((prefix >> 2) & 0x3u) {
        case ITEM_GLOBAL:
            switch (prefix >> 4) {
            case GLOBAL_USAGE_PAGE:
                g.page = data;
                break;
            case GLOBAL_LOGICAL_MIN:
                g.logical_min = signed_of(data, size);
                break;
            case GLOBAL_LOGICAL_MAX:
                g.logical_max = signed_of(data, size);
                break;
            case GLOBAL_REPORT_SIZE:
                g.size = data;
                break;
            case GLOBAL_REPORT_COUNT:
                g.count = data;
                break;
            case GLOBAL_REPORT_ID:
                if (data == 0 || data > 255u) {
                    return false;
                }

                g.id = data;
                *uses_ids = true;
                break;
            case GLOBAL_PUSH:
                if (depth == STACK_DEPTH) {
                    return false;
                }

                stack[depth++] = g;
                break;
            case GLOBAL_POP:
                if (depth == 0) {
                    return false;
                }

                g = stack[--depth];
                break;
            default:
                break;
            }

            break;

        case ITEM_LOCAL:
            switch (prefix >> 4) {
            case LOCAL_USAGE:
                if (nusages < USAGES_KEPT) {
                    usages[nusages] = data;
                    whole[nusages] = size == 4u;
                    nusages++;
                }

                break;
            case LOCAL_USAGE_MIN:
                usage_min = data;
                min_whole = size == 4u;
                have_min = true;
                break;
            case LOCAL_USAGE_MAX:
                usage_max = data;
                have_max = true;
                break;
            default:
                break;
            }

            break;

        case ITEM_MAIN:
            if ((prefix >> 4) == MAIN_INPUT) {
                uint64_t total = (uint64_t)g.size * g.count;
                struct hid_input in;

                if (walk_bits[g.id] + total > REPORT_BITS_MOST) {
                    return false;
                }

                in.id = g.id;
                in.page = g.page;
                in.size = g.size;
                in.count = g.count;
                in.flags = data;
                in.logical_min = g.logical_min;
                in.logical_max = g.logical_max;
                in.bit = walk_bits[g.id];
                in.usages = usages;
                in.whole = whole;
                in.nusages = nusages;
                in.have_range = have_min && have_max;
                in.usage_min = usage_min;
                in.usage_max = usage_max;
                in.min_whole = min_whole;
                input(&in, ctx);

                walk_bits[g.id] += (uint32_t)total;
            }

            /* Local items end at every Main item (6.2.2.8). */
            nusages = 0;
            have_min = false;
            have_max = false;
            break;

        default:
            break;
        }
    }

    return true;
}

/* The usage of a variable Input item's field `i`, page and all (6.2.2.8):
 * its own Usage, the last one repeated for fields past them, or the range's;
 * false when it has none. */
static bool usage_of(const struct hid_input *in, uint32_t i, uint32_t *usage)
{
    bool own_page;
    uint32_t u;

    if (in->nusages > 0) {
        unsigned k = i < in->nusages ? i : in->nusages - 1u;

        u = in->usages[k];
        own_page = in->whole[k];
    } else if (in->have_range && in->usage_min + i <= in->usage_max) {
        u = in->usage_min + i;
        own_page = in->min_whole;
    } else {
        return false;
    }

    *usage = own_page ? u : ((in->page << 16) | (u & 0xFFFFu));
    return true;
}

/* ------------------------------------------------------------- a mouse */

struct mouse_walk {
    int mouse;
};

static void mouse_input(const struct hid_input *in, void *ctx)
{
    struct mouse_walk *w = ctx;
    struct report_seen *s = &seen[in->id];
    uint32_t i, usage;

    if ((in->flags & INPUT_CONSTANT) == 0
        && (in->flags & INPUT_VARIABLE) != 0 && in->size != 0) {
        /* At most 65535 fields: size is at least 1 and the walk bounded the
         * report's length. */
        for (i = 0; i < in->count; i++) {
            if (!usage_of(in, i, &usage)) {
                break;
            }

            found_field(s, usage, in->bit + i * in->size, in->size,
                        (in->flags & INPUT_RELATIVE) != 0,
                        in->logical_min < 0);
        }
    }

    if (w->mouse < 0 && s->has_x && s->has_y) {
        w->mouse = (int)in->id;
    }
}

void usb_decode_mouse_report(const uint8_t *bytes, unsigned length,
                             struct usb_mouse_report *out)
{
    struct mouse_walk w = { -1 };
    bool uses_ids;
    const struct report_seen *r;

    memset(out, 0, sizeof(*out));
    memset(seen, 0, sizeof(seen));

    if (!hid_walk(bytes, length, mouse_input, &w, &uses_ids)) {
        return;
    }

    /* Fields before the first ID, in a descriptor that uses IDs, belong to
     * no report that can arrive. */
    if (w.mouse < 0 || (uses_ids && w.mouse == 0)) {
        return;
    }

    r = &seen[w.mouse];

    if (!r->relative_x || !r->relative_y) {
        return;
    }

    out->ok = true;
    out->id = (uint8_t)(uses_ids ? w.mouse : 0);
    out->buttons = (uint8_t)r->buttons;
    out->buttons_at = (uint16_t)r->buttons_at;
    out->x_at = (uint16_t)r->x_at;
    out->y_at = (uint16_t)r->y_at;
    out->x_bits = (uint8_t)r->x_bits;
    out->y_bits = (uint8_t)r->y_bits;
    out->x_signed = r->x_signed;
    out->y_signed = r->y_signed;
    out->bits = (uint16_t)walk_bits[w.mouse];
    out->wheel_at = (uint16_t)r->wheel_at;
    out->wheel_bits = (uint8_t)r->wheel_bits;
    out->wheel_signed = r->wheel_signed;
}

/* ---------------------------------------------------------- a keyboard */

#define PAGE_KEYBOARD       0x0007u

/* Each report's Keyboard page fields: the modifiers' eight bits at bit 0,
 * and six key slots of a byte each at bit 16. */
struct keyboard_walk {
    bool modifiers[256];
    bool slots[256];
};

static void keyboard_input(const struct hid_input *in, void *ctx)
{
    struct keyboard_walk *w = ctx;

    if (in->page != PAGE_KEYBOARD || (in->flags & INPUT_CONSTANT) != 0) {
        return;
    }

    if ((in->flags & INPUT_VARIABLE) != 0 && in->size == 1u && in->count == 8u
        && in->bit == 0u) {
        w->modifiers[in->id] = true;
    } else if ((in->flags & INPUT_VARIABLE) == 0 && in->size == 8u
               && in->count == 6u && in->bit == 16u) {
        w->slots[in->id] = true;
    }
}

void usb_decode_keyboard_report(const uint8_t *bytes, unsigned length,
                                struct usb_keyboard_report *out)
{
    static struct keyboard_walk w;
    bool uses_ids;
    unsigned id;

    memset(out, 0, sizeof(*out));
    memset(&w, 0, sizeof(w));

    if (!hid_walk(bytes, length, keyboard_input, &w, &uses_ids)) {
        return;
    }

    for (id = uses_ids ? 1u : 0u; id < 256u; id++) {
        if (w.modifiers[id] && w.slots[id] && walk_bits[id] == 64u) {
            out->ok = true;
            out->id = (uint8_t)id;
            return;
        }
    }
}

/* --------------------------------------------------------- media keys */

/*
 * **The keys a keyboard sends beside its typing** - mute, the volume, play,
 * next and previous - on the Consumer page, 0Ch (HUT 1.4 15), and in the
 * evdev numbers every key here is. A keyboard puts them in a second HID
 * interface, because the boot protocol has no room for them.
 */
#define PAGE_CONSUMER       0x000Cu
#define USAGE_APPLE_FN      0x00FF0003u     /* Apple's Fn, a vendor usage */

#define EV_MUTE             113u
#define EV_VOLUMEDOWN       114u
#define EV_VOLUMEUP         115u
#define EV_NEXTSONG         163u
#define EV_PLAYPAUSE        164u
#define EV_PREVIOUSSONG     165u
#define EV_STOPCD           166u
#define EV_SCALE            120u    /* every window at once */
#define EV_BACK             158u
#define EV_HOMEPAGE         172u
#define EV_SEARCH           217u
#define EV_BRIGHTNESSDOWN   224u
#define EV_BRIGHTNESSUP     225u
#define EV_VOICECOMMAND     582u
#define EV_F7               65u
#define EV_F8               66u
#define EV_F9               67u
#define EV_F10              68u
#define EV_F11              87u
#define EV_F12              88u

uint16_t usb_decode_consumer(uint16_t usage)
{
    switch (usage) {
    case 0xE2u: return EV_MUTE;             /* Mute */
    case 0xE9u: return EV_VOLUMEUP;         /* Volume Increment */
    case 0xEAu: return EV_VOLUMEDOWN;       /* Volume Decrement */
    case 0xCDu: return EV_PLAYPAUSE;        /* Play/Pause */
    case 0xB5u: return EV_NEXTSONG;         /* Scan Next Track */
    case 0xB6u: return EV_PREVIOUSSONG;     /* Scan Previous Track */
    case 0xB7u: return EV_STOPCD;           /* Stop */
    case 0x6Fu: return EV_BRIGHTNESSUP;     /* Display Brightness Increment */
    case 0x70u: return EV_BRIGHTNESSDOWN;   /* Display Brightness Decrement */
    case 0xCFu: return EV_VOICECOMMAND;     /* Voice Command */
    case 0x221u: return EV_SEARCH;          /* AC Search */
    case 0x223u: return EV_HOMEPAGE;        /* AC Home */
    case 0x224u: return EV_BACK;            /* AC Back */
    case 0x29Fu: return EV_SCALE;           /* AC Desktop Show All Windows */
    default:    return 0;
    }
}

uint16_t usb_decode_apple_fkey(uint16_t code)
{
    switch (code) {
    case EV_F7:  return EV_PREVIOUSSONG;
    case EV_F8:  return EV_PLAYPAUSE;
    case EV_F9:  return EV_NEXTSONG;
    case EV_F10: return EV_MUTE;
    case EV_F11: return EV_VOLUMEDOWN;
    case EV_F12: return EV_VOLUMEUP;
    default:     return 0;
    }
}

static void media_input(const struct hid_input *in, void *ctx)
{
    struct usb_media_report *out = ctx;
    uint32_t i, usage;

    if ((in->flags & INPUT_CONSTANT) != 0 || in->size == 0 || in->size > 16u
        || in->id > 255u) {
        return;
    }

    if ((in->flags & INPUT_VARIABLE) != 0) {
        /* One field a usage: a key of its own, or Apple's Fn. */
        for (i = 0; i < in->count; i++) {
            uint16_t code;

            if (!usage_of(in, i, &usage)) {
                break;
            }

            if (usage == USAGE_APPLE_FN && !out->fn) {
                out->fn = true;
                out->fn_id = (uint8_t)in->id;
                out->fn_at = (uint16_t)(in->bit + i * in->size);
                continue;
            }

            if ((usage >> 16) != PAGE_CONSUMER) {
                continue;
            }

            code = usb_decode_consumer((uint16_t)(usage & 0xFFFFu));

            if (code != 0 && out->nkeys < USB_MEDIA_KEYS) {
                out->keys[out->nkeys].id = (uint8_t)in->id;
                out->keys[out->nkeys].at = (uint16_t)(in->bit + i * in->size);
                out->keys[out->nkeys].bits = (uint8_t)in->size;
                out->keys[out->nkeys].code = code;
                out->nkeys++;
            }
        }

        return;
    }

    /* An array: each field holds the usage of a key that is down, as an
     * index from the Logical Minimum into the Usage range (6.2.2.5). */
    if (in->page == PAGE_CONSUMER && in->have_range && !in->min_whole
        && in->count > 0 && in->count <= 16u && out->narrays < USB_MEDIA_ARRAYS) {
        struct usb_media_array *a = &out->arrays[out->narrays++];

        a->id = (uint8_t)in->id;
        a->at = (uint16_t)in->bit;
        a->bits = (uint8_t)in->size;
        a->count = (uint8_t)in->count;
        a->usage_min = (uint16_t)in->usage_min;
        a->usage_max = (uint16_t)in->usage_max;
        a->logical_min = in->logical_min;
        a->logical_max = in->logical_max;
    }
}

void usb_decode_media_report(const uint8_t *bytes, unsigned length,
                             struct usb_media_report *out)
{
    bool uses_ids;

    memset(out, 0, sizeof(*out));

    if (!hid_walk(bytes, length, media_input, out, &uses_ids)) {
        memset(out, 0, sizeof(*out));
        return;
    }

    out->ids = uses_ids;
    out->ok = out->nkeys > 0 || out->narrays > 0 || out->fn;
}

/* Whether `code` is among the `n` of `list`. */
static bool among(const uint16_t *list, unsigned n, uint16_t code)
{
    unsigned i;

    for (i = 0; i < n; i++) {
        if (list[i] == code) {
            return true;
        }
    }

    return false;
}

unsigned usb_decode_media_changes(const struct usb_media_report *layout,
                                  const uint8_t *report, unsigned length,
                                  struct usb_media_held *held,
                                  struct usb_key_change *out, unsigned max)
{
    uint16_t down[USB_MEDIA_HELD];
    unsigned ndown = 0, n = 0, i, k;
    uint8_t id = 0;
    const uint8_t *body = report;
    unsigned body_length = length;

    if (layout == NULL || !layout->ok || report == NULL || length == 0) {
        return 0;
    }

    if (layout->ids) {
        id = report[0];
        body = report + 1;
        body_length = length - 1u;
    }

    /* What this report says is down: its own fields, by its ID. */
    for (i = 0; i < layout->nkeys; i++) {
        const struct usb_media_key *key = &layout->keys[i];

        if (key->id == id && ndown < USB_MEDIA_HELD
            && usb_report_field(body, body_length, key->at, key->bits, false) != 0
            && !among(down, ndown, key->code)) {
            down[ndown++] = key->code;
        }
    }

    for (i = 0; i < layout->narrays; i++) {
        const struct usb_media_array *a = &layout->arrays[i];

        if (a->id != id) {
            continue;
        }

        for (k = 0; k < a->count; k++) {
            int32_t v = usb_report_field(body, body_length, a->at + k * a->bits,
                                         a->bits, a->logical_min < 0);
            uint32_t usage;
            uint16_t code;

            /* Outside the Logical range is "nothing down" (6.2.2.5). */
            if (v < a->logical_min || v > a->logical_max) {
                continue;
            }

            usage = a->usage_min + (uint32_t)(v - a->logical_min);

            if (usage > a->usage_max) {
                continue;
            }

            code = usb_decode_consumer((uint16_t)usage);

            if (code == 0 && usage != 0) {
                held->unknown = (uint16_t)usage;
            }

            if (code != 0 && ndown < USB_MEDIA_HELD && !among(down, ndown, code)) {
                down[ndown++] = code;
            }
        }
    }

    if (layout->fn && layout->fn_id == id) {
        held->fn = usb_report_field(body, body_length, layout->fn_at, 1, false) != 0;
    }

    /* Let go of what this report's ID held and no longer does... */
    for (i = 0; i < held->n;) {
        if (held->id[i] == id && !among(down, ndown, held->code[i])) {
            if (n < max) {
                out[n].code = held->code[i];
                out[n].down = 0;
                out[n].reserved = 0;
                n++;
            }

            held->n--;
            held->code[i] = held->code[held->n];
            held->id[i] = held->id[held->n];
        } else {
            i++;
        }
    }

    /* ...and what went down. */
    for (i = 0; i < ndown; i++) {
        bool was = false;

        for (k = 0; k < held->n; k++) {
            if (held->code[k] == down[i]) {
                was = true;
                break;
            }
        }

        if (was || held->n == USB_MEDIA_HELD) {
            continue;
        }

        held->code[held->n] = down[i];
        held->id[held->n] = id;
        held->n++;

        if (n < max) {
            out[n].code = down[i];
            out[n].down = 1;
            out[n].reserved = 0;
            n++;
        }
    }

    return n;
}

/* ------------------------------------------- a device's HID interfaces */

unsigned usb_decode_hid_interfaces(const uint8_t *bytes, unsigned length,
                                   struct usb_hid_interface *out, unsigned max)
{
    unsigned total, at, n = 0;
    bool in_hid = false, taken = false;
    struct usb_hid_interface now;

    if (bytes == NULL || length < CONFIG_LENGTH
        || bytes[0] < CONFIG_LENGTH || bytes[1] != DESC_CONFIGURATION) {
        return 0;
    }

    total = bytes[CONFIG_TOTAL] | (unsigned)bytes[CONFIG_TOTAL + 1u] << 8;

    if (total < CONFIG_LENGTH || total > length) {
        return 0;
    }

    memset(&now, 0, sizeof(now));

    for (at = 0; at < total; at += bytes[at]) {
        const uint8_t *d = bytes + at;

        if (total - at < 2u || d[0] < 2u || d[0] > total - at) {
            return n;
        }

        if (d[1] == DESC_INTERFACE && d[0] >= IFACE_LENGTH) {
            in_hid = d[IFACE_CLASS] == CLASS_HID && d[IFACE_ALTERNATE] == 0;
            taken = false;
            memset(&now, 0, sizeof(now));
            now.interface = d[IFACE_NUMBER];
            now.subclass = d[IFACE_SUBCLASS];
            now.protocol = d[IFACE_PROTOCOL];
        } else if (d[1] == DESC_HID && d[0] >= HID_LENGTH && in_hid) {
            unsigned k;

            for (k = 0; k < d[HID_COUNT] && HID_ENTRIES + 3u * (k + 1u) <= d[0];
                 k++) {
                const uint8_t *entry = d + HID_ENTRIES + 3u * k;

                if (entry[0] == DESC_REPORT) {
                    now.report_length = (uint16_t)(entry[1] | (unsigned)entry[2] << 8);
                    break;
                }
            }
        } else if (d[1] == DESC_ENDPOINT && d[0] >= EP_LENGTH && in_hid && !taken) {
            unsigned packet = d[EP_PACKET] | (unsigned)d[EP_PACKET + 1u] << 8;

            /* Its first interrupt IN, as the keyboard's own is found. */
            if ((d[EP_ADDRESS] & EP_IN) != 0
                && (d[EP_ADDRESS] & EP_NUMBER) != 0
                && (d[EP_ATTRIBUTES] & EP_TYPE) == EP_INTERRUPT
                && (packet & 0x7FFu) != 0) {
                now.endpoint = (uint8_t)(d[EP_ADDRESS] & EP_NUMBER);
                now.packet = (uint16_t)(packet & 0x7FFu);
                now.extra = (uint8_t)((packet >> 11) & 0x3u);
                now.interval = d[EP_INTERVAL];
                taken = true;

                if (n < max) {
                    out[n++] = now;
                }
            }
        }
    }

    return n;
}

int32_t usb_report_field(const uint8_t *report, unsigned length, unsigned at,
                         unsigned bits, bool is_signed)
{
    uint32_t value = 0;
    unsigned i;

    if (report == NULL || bits == 0 || bits > 32u || length > 0x10000000u
        || at > length * 8u || bits > length * 8u - at) {
        return 0;
    }

    for (i = 0; i < bits; i++) {
        unsigned bit = at + i;

        value |= (uint32_t)((report[bit / 8u] >> (bit % 8u)) & 1u) << i;
    }

    if (is_signed && bits < 32u && ((value >> (bits - 1u)) & 1u) != 0) {
        value |= ~0u << bits;
    }

    /* Two's complement without leaning on the conversion to a signed type. */
    return (value & 0x80000000u) != 0 ? -(int32_t)(~value) - 1
                                      : (int32_t)value;
}

/*
 * `usb_decode_vendor_bulk`: the same walk, by each descriptor's own length
 * and never past `length` (9.4.3, 9.5), with the configuration's value from
 * its descriptor (Table 9-10), an interface's number, setting, class,
 * subclass and protocol from bytes 2, 3, 5, 6 and 7 of its own (Table 9-12),
 * and an endpoint's address, its attributes' transfer type - 2 is bulk -
 * and wMaxPacketSize from bytes 2, 3 and 4-5 of its (Table 9-13). An
 * endpoint belongs to the interface descriptor before it.
 */
void usb_decode_vendor_bulk(const uint8_t *bytes, unsigned length,
                            struct usb_vendor_bulk *out)
{
    unsigned at = 0;
    bool inside = false;

    memset(out, 0, sizeof(*out));

    while (length - at >= 2u) {
        unsigned len = bytes[at], type = bytes[at + 1];

        if (len < 2u || len > length - at) {
            break;
        }

        if (type == 2u && len >= 9u) {
            out->configuration = bytes[at + 5];
        } else if (type == 4u && len >= 9u) {
            inside = !out->ok && bytes[at + 3] == 0u && bytes[at + 5] == 0xFFu
                     && bytes[at + 6] == 0xFFu && bytes[at + 7] == 0xFFu;
            if (inside) {
                out->ok = true;
                out->interface = bytes[at + 2];
            }
        } else if (type == 5u && len >= 7u && inside
                   && (bytes[at + 3] & 3u) == 2u && (bytes[at + 2] & 0x0Fu) != 0) {
            uint8_t ep = bytes[at + 2] & 0x0Fu;
            uint16_t packet = (uint16_t)((bytes[at + 4]
                                          | (unsigned)bytes[at + 5] << 8) & 0x7FFu);

            if ((bytes[at + 2] & 0x80u) != 0) {
                if (out->bulk_in == 0u) {
                    out->bulk_in = ep;
                    out->bulk_in_packet = packet;
                }
            } else if (out->outs < USB_VENDOR_OUTS_MAX) {
                out->bulk_out[out->outs] = ep;
                out->bulk_out_packet[out->outs++] = packet;
            } else {
                out->more_outs = true;
            }
        }

        at += len;
    }

    if (!out->ok) {
        memset(out, 0, sizeof(*out));
    }
}
