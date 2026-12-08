/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A Classic keyboard, connected, paired and typing. `classic.h` says what
 * and why; the section numbers are the Core specification's, Volume 4
 * Part E, unless they say otherwise.
 */

#include "classic.h"

#include <string.h>

#include "../../include/bytes.h"

/* DM1, DH1, DM3, DH3, DM5 and DH5: every ACL packet type a basic-rate
 * link has (7.1.5). */
#define PACKET_TYPES        0xCC18u

/* Page scan only (7.3.18). */
#define SCAN_PAGE           0x02u

/* Become the central on a link a device opens: the host polls a keyboard,
 * as Linux's HID host does (7.1.8). */
#define ROLE_CENTRAL        0x00u

void classic_start(struct classic *c, uint16_t acl_length,
                   uint16_t acl_packets)
{
    struct classic_key keys[CLASSIC_KEYS_KEPT];
    unsigned age = c->key_age;

    /* What was paired survives a new adapter; nothing else does. */
    memcpy(keys, c->keys, sizeof keys);
    memset(c, 0, sizeof *c);
    memcpy(c->keys, keys, sizeof keys);
    c->key_age = age;

    c->acl_length = acl_length;
    c->acl_packets = acl_packets;
    c->acl_free = acl_packets;
}

void classic_reset(struct classic *c)
{
    classic_start(c, c->acl_length, c->acl_packets);
}

void classic_out_clear(struct classic_out *out)
{
    memset(out, 0, sizeof *out);
}

/*------------------------------------------------------------------ helpers */

static void command(struct classic_out *out, uint16_t opcode,
                    const uint8_t *params, unsigned length)
{
    struct classic_command *k;

    if (out->commands == CLASSIC_COMMANDS_MAX
        || length > CLASSIC_COMMAND_PARAMS) {
        out->commands_dropped++;
        return;
    }

    k = &out->cmd[out->commands++];
    k->opcode = opcode;
    k->length = (uint8_t)length;
    if (length != 0) {
        memcpy(k->params, params, length);
    }
}

/* A command whose only parameter is an address. */
static void to_address(struct classic_out *out, uint16_t opcode,
                       const uint8_t address[6])
{
    command(out, opcode, address, 6);
}

static void to_handle(struct classic_out *out, uint16_t opcode,
                      uint16_t handle)
{
    uint8_t p[2];

    put_le16(p, handle);
    command(out, opcode, p, 2);
}

static void news(struct classic_out *out, uint32_t what,
                 const uint8_t address[6])
{
    out->news |= what;
    memcpy(out->address, address, 6);
}

static struct classic_link *by_address(struct classic *c,
                                       const uint8_t address[6])
{
    unsigned i;

    for (i = 0; i < CLASSIC_LINKS; i++) {
        if (c->link[i].state != CLASSIC_FREE
            && memcmp(c->link[i].address, address, 6) == 0) {
            return &c->link[i];
        }
    }
    return 0;
}

static struct classic_link *by_handle(struct classic *c, uint16_t handle)
{
    unsigned i;

    for (i = 0; i < CLASSIC_LINKS; i++) {
        if (c->link[i].state == CLASSIC_UP && c->link[i].handle == handle) {
            return &c->link[i];
        }
    }
    return 0;
}

const struct classic_link *classic_link_to(const struct classic *c,
                                           const uint8_t address[6])
{
    unsigned i;

    for (i = 0; i < CLASSIC_LINKS; i++) {
        if (c->link[i].state == CLASSIC_UP
            && memcmp(c->link[i].address, address, 6) == 0) {
            return &c->link[i];
        }
    }
    return 0;
}

static struct classic_link *new_link(struct classic *c,
                                     const uint8_t address[6], uint8_t state)
{
    unsigned i;

    for (i = 0; i < CLASSIC_LINKS; i++) {
        struct classic_link *k = &c->link[i];

        if (k->state == CLASSIC_FREE) {
            memset(k, 0, sizeof *k);
            memcpy(k->address, address, 6);
            k->state = state;
            l2cap_start(&k->l2);
            bthid_start(&k->hid);
            return k;
        }
    }
    return 0;
}

static struct classic_key *key_for(struct classic *c, const uint8_t address[6])
{
    unsigned i;

    for (i = 0; i < CLASSIC_KEYS_KEPT; i++) {
        if (c->keys[i].used && memcmp(c->keys[i].address, address, 6) == 0) {
            return &c->keys[i];
        }
    }
    return 0;
}

bool classic_paired(const struct classic *c, const uint8_t address[6])
{
    return key_for((struct classic *)c, address) != 0;
}

const struct classic_key *classic_key_for(const struct classic *c,
                                          const uint8_t address[6])
{
    return key_for((struct classic *)c, address);
}

static void forget_key(struct classic *c, const uint8_t address[6])
{
    struct classic_key *k = key_for(c, address);

    if (k != 0) {
        memset(k, 0, sizeof *k);
    }
}

/* A key kept: in its device's place, a free one, or the oldest's. */
static void keep_key(struct classic *c, const uint8_t address[6],
                     const uint8_t key[CLASSIC_LINK_KEY], uint8_t type)
{
    struct classic_key *k = key_for(c, address);
    unsigned i;

    for (i = 0; k == 0 && i < CLASSIC_KEYS_KEPT; i++) {
        if (!c->keys[i].used) {
            k = &c->keys[i];
        }
    }
    for (i = 0; k == 0 && i < CLASSIC_KEYS_KEPT; i++) {
        if (i == 0 || c->keys[i].age < k->age) {
            k = &c->keys[i];
        }
    }

    k->used = true;
    memcpy(k->address, address, 6);
    memcpy(k->key, key, CLASSIC_LINK_KEY);
    k->type = type;
    k->age = ++c->key_age;
}

bool classic_key_add(struct classic *c, const uint8_t address[6],
                     const uint8_t key[CLASSIC_LINK_KEY], uint8_t type)
{
    unsigned i;

    if (type != 0x04u && type != 0x05u && type != 0x07u && type != 0x08u) {
        return false;
    }

    /* Room: its own place, or a free one - never an older device's. */
    if (key_for(c, address) == 0) {
        for (i = 0; i < CLASSIC_KEYS_KEPT && c->keys[i].used; i++) {
        }
        if (i == CLASSIC_KEYS_KEPT) {
            return false;
        }
    }

    keep_key(c, address, key, type);
    return true;
}

static bool pairing_with(const struct classic *c, const uint8_t address[6])
{
    return c->pair.state != CLASSIC_PAIR_NONE
        && c->pair.state != CLASSIC_PAIR_DONE
        && c->pair.state != CLASSIC_PAIR_FAILED
        && memcmp(c->pair.address, address, 6) == 0;
}

static void failed(struct classic *c, uint8_t why, uint8_t status,
                   struct classic_out *out)
{
    if (c->pair.state == CLASSIC_PAIR_NONE || c->pair.state == CLASSIC_PAIR_DONE
        || c->pair.state == CLASSIC_PAIR_FAILED) {
        return;
    }

    c->pair.state = CLASSIC_PAIR_FAILED;
    c->pair.why = why;
    c->pair.status = status;
    news(out, CLASSIC_NEWS_FAILED, c->pair.address);
}

/* The link let go, once: a keyboard closing both its channels asks it
 * twice. */
static void disconnect(struct classic_link *k, uint8_t reason,
                       struct classic_out *out)
{
    uint8_t p[3];

    if (k->leaving) {
        return;
    }
    k->leaving = true;
    put_le16(p, k->handle);
    p[2] = reason;
    command(out, HCI_DISCONNECT, p, 3);
}

bool classic_forget(struct classic *c, const uint8_t address[6],
                    struct classic_out *out)
{
    struct classic_link *k = by_address(c, address);
    bool had = key_for(c, address) != 0;

    forget_key(c, address);

    if (k != 0 && k->state == CLASSIC_UP) {
        disconnect(k, 0x13u, out);
    }

    return had || k != 0;
}

bool classic_disconnect(struct classic *c, const uint8_t address[6],
                        struct classic_out *out)
{
    struct classic_link *k = by_address(c, address);

    if (k == 0 || k->state != CLASSIC_UP) {
        return false;
    }

    disconnect(k, 0x13u, out);
    return true;
}

void classic_input(struct classic_out *out, const struct bthid_input *in)
{
    unsigned i;

    for (i = 0; i < in->key_count && out->key_count < CLASSIC_KEYS_MAX; i++) {
        out->keys[out->key_count++] = in->keys[i];
    }
    if (in->moved) {
        out->moved = true;
        out->dx += in->dx;
        out->dy += in->dy;
        out->wheel += in->wheel;
    }
}

/* The link's held keys and buttons let go, into `out`. */
static void release(struct classic_link *k, struct classic_out *out)
{
    struct bthid_input in;

    memset(&in, 0, sizeof in);
    bthid_release(&k->hid, &in);
    classic_input(out, &in);
}

uint32_t classic_buttons(const struct classic *c)
{
    uint32_t held = 0;
    unsigned i;

    for (i = 0; i < CLASSIC_LINKS; i++) {
        if (c->link[i].state == CLASSIC_UP) {
            held |= c->link[i].hid.buttons;
        }
    }
    return held;
}

/*------------------------------------------------------- L2CAP and HID */

/* A frame for `handle`, to wait for a buffer. */
static void queue_frame(struct classic *c, uint16_t handle,
                        const uint8_t *bytes, unsigned length)
{
    struct classic_frame *f;

    if (c->tx_count == CLASSIC_TX || length > sizeof f->bytes) {
        c->tx_dropped++;
        return;
    }

    f = &c->tx[(c->tx_head + c->tx_count) % CLASSIC_TX];
    f->handle = handle;
    f->length = (uint16_t)length;
    f->sent = 0;
    memcpy(f->bytes, bytes, length);
    c->tx_count++;
}

static void frames(struct classic *c, struct classic_link *k,
                   const struct l2cap_out *l)
{
    unsigned i;

    for (i = 0; i < l->frames; i++) {
        queue_frame(c, k->handle, l->frame[i], l->length[i]);
    }
}

/*
 * Both of HID's channels open: the Report descriptor asked for by SDP first,
 * then the protocol it allows. A device that has no SDP, or no descriptor in
 * it, is read in boot protocol.
 */
static void hid_ready(struct classic_link *k, struct l2cap_out *more)
{
    uint8_t b;

    if (k->hid.control == 0 || k->hid.interrupt == 0) {
        return;
    }
    if (!k->hid.described && k->sdp_cid == 0) {
        sdp_start(&k->sdp);
        k->sdp_cid = l2cap_connect(&k->l2, SDP_PSM, more);
        if (k->sdp_cid == 0) {
            bthid_describe(&k->hid, 0, 0);
        }
    }
    if (bthid_ready(&k->hid, &b)) {
        (void)l2cap_send(&k->l2, k->hid.control, &b, 1, more);
    }
}

/* The SDP channel's news: opened, an answer, or closed before the end. */
static void sdp_said(struct classic_link *k, const struct l2cap_note *n,
                     struct l2cap_out *more)
{
    uint8_t ask[SDP_REQUEST_MAX];
    const uint8_t *descriptor;
    unsigned length;
    int got;

    if (n->kind == L2CAP_NOTE_OPEN) {
        (void)l2cap_send(&k->l2, k->sdp_cid, ask, sdp_request(&k->sdp, ask),
                         more);
        return;
    }
    if (n->kind == L2CAP_NOTE_CLOSED) {
        k->sdp_cid = 0;
        if (!k->hid.described) {
            bthid_describe(&k->hid, 0, 0);
            hid_ready(k, more);
        }
        return;
    }

    got = sdp_answer(&k->sdp, n->data, n->length);
    if (got == SDP_MORE) {
        (void)l2cap_send(&k->l2, k->sdp_cid, ask, sdp_request(&k->sdp, ask),
                         more);
        return;
    }
    if (got == SDP_DONE && sdp_report_descriptor(&k->sdp, &descriptor, &length)) {
        bthid_describe(&k->hid, descriptor, length);
    } else {
        bthid_describe(&k->hid, 0, 0);
    }
    l2cap_disconnect(&k->l2, k->sdp_cid, more);
    hid_ready(k, more);
}

/*
 * **What L2CAP said, acted on.** Its frames are queued; a channel that
 * opened is HID's control or interrupt, and the first lets us open the
 * second when we are the side opening them; data on control is HID's
 * answers, data on interrupt its reports. Anything this sends in turn goes
 * through `more`, whose frames are queued after.
 */
static void l2cap_said(struct classic *c, struct classic_link *k,
                       const struct l2cap_out *l, struct classic_out *out)
{
    struct l2cap_out *more = &c->scratch[1];
    struct bthid_input in;
    unsigned i;

    frames(c, k, l);
    l2cap_out_clear(more);

    for (i = 0; i < l->notes; i++) {
        const struct l2cap_note *n = &l->note[i];

        if (k->sdp_cid != 0 && n->cid == k->sdp_cid) {
            sdp_said(k, n, more);
            continue;
        }

        switch (n->kind) {
        case L2CAP_NOTE_OPEN:
            if (n->psm == L2CAP_PSM_HID_CONTROL) {
                k->hid.control = n->cid;
                if (k->pairing
                    && !l2cap_has_psm(&k->l2, L2CAP_PSM_HID_INTERRUPT)) {
                    (void)l2cap_connect(&k->l2, L2CAP_PSM_HID_INTERRUPT, more);
                }
            } else if (n->psm == L2CAP_PSM_HID_INTERRUPT) {
                k->hid.interrupt = n->cid;
            }
            hid_ready(k, more);
            break;

        case L2CAP_NOTE_CLOSED:
            if (n->cid == k->hid.control || n->cid == k->hid.interrupt
                || n->result != 0) {
                release(k, out);
                if (k->pairing) {
                    failed(c, CLASSIC_WHY_CHANNELS, 0, out);
                }
                bthid_start(&k->hid);
                k->hid_up = false;
                /* A keyboard that closes its channels is done with the
                 * link: let the radio go too. */
                disconnect(k, HCI_ERROR_USER_ENDED, out);
            }
            break;

        case L2CAP_NOTE_DATA:
            if (n->cid == k->hid.control) {
                switch (bthid_control(&k->hid, n->data, n->length)) {
                case BTHID_ON:
                    k->hid_up = true;
                    news(out, CLASSIC_NEWS_KEYBOARD, k->address);
                    if (k->pairing && pairing_with(c, k->address)) {
                        c->pair.state = CLASSIC_PAIR_DONE;
                    }
                    k->pairing = false;
                    break;
                case BTHID_REFUSED:
                    failed(c, CLASSIC_WHY_HID, 0, out);
                    disconnect(k, HCI_ERROR_USER_ENDED, out);
                    break;
                case BTHID_UNPLUGGED:
                    /* Leaving for good: its key goes with it (HID 1.1
                     * 7.4.2.1, virtual cable unplug). */
                    forget_key(c, k->address);
                    disconnect(k, HCI_ERROR_USER_ENDED, out);
                    break;
                default:
                    break;
                }
            } else if (n->cid == k->hid.interrupt) {
                memset(&in, 0, sizeof in);
                bthid_interrupt(&k->hid, n->data, n->length, &in);
                classic_input(out, &in);
            }
            break;

        case L2CAP_NOTE_SECURITY:
            /* A device opens a channel on a link not yet secure: its
             * security started, and the channel answered when done. */
            if (!k->authenticating && !k->encrypted) {
                k->authenticating = true;
                to_handle(out, HCI_AUTH_REQUESTED, k->handle);
            }
            break;

        default:
            break;
        }
    }

    frames(c, k, more);
}

/*------------------------------------------------------------- requests */

void classic_setup(struct classic_out *out)
{
    uint8_t on = 1, scan = SCAN_PAGE;

    command(out, HCI_WRITE_SSP_MODE, &on, 1);
    command(out, HCI_WRITE_SCAN_ENABLE, &scan, 1);
}

void classic_quiet(struct classic *c, struct classic_out *out)
{
    uint8_t none = 0;
    unsigned i;

    for (i = 0; i < CLASSIC_LINKS; i++) {
        if (c->link[i].state == CLASSIC_UP) {
            disconnect(&c->link[i], 0x13u, out);
        }
    }

    command(out, HCI_WRITE_SCAN_ENABLE, &none, 1);
}

static void authenticate(struct classic *c, struct classic_link *k,
                         struct classic_out *out)
{
    k->authenticating = true;
    c->pair.state = CLASSIC_PAIR_AUTHENTICATING;
    to_handle(out, HCI_AUTH_REQUESTED, k->handle);
}

bool classic_pair(struct classic *c, const uint8_t address[6],
                  struct classic_out *out)
{
    struct classic_link *k;
    uint8_t p[13];

    if (c->pair.state != CLASSIC_PAIR_NONE && c->pair.state != CLASSIC_PAIR_DONE
        && c->pair.state != CLASSIC_PAIR_FAILED) {
        return false;
    }

    memset(&c->pair, 0, sizeof c->pair);
    memcpy(c->pair.address, address, 6);
    forget_key(c, address);

    k = by_address(c, address);
    if (k != 0 && k->state == CLASSIC_UP) {
        k->pairing = true;
        authenticate(c, k, out);
        return true;
    }
    if (k != 0) {
        c->pair.state = CLASSIC_PAIR_CONNECTING;
        k->pairing = true;
        return true;
    }

    k = new_link(c, address, CLASSIC_PAGING);
    if (k == 0) {
        c->pair.state = CLASSIC_PAIR_CONNECTING;
        failed(c, CLASSIC_WHY_NO_ROOM, 0, out);
        return true;
    }
    k->pairing = true;
    c->pair.state = CLASSIC_PAIR_CONNECTING;

    /* Its address, every packet type, page scan repetition R1 - what an
     * inquiry here has always said - a reserved byte, no clock offset, and
     * a role switch allowed (7.1.5). */
    memcpy(p, address, 6);
    put_le16(p + 6, PACKET_TYPES);
    p[8] = 0x01;
    p[9] = 0x00;
    put_le16(p + 10, 0);
    p[12] = 0x01;
    command(out, HCI_CREATE_CONNECTION, p, sizeof p);

    return true;
}

/*--------------------------------------------------------------- events */

static void connection_complete(struct classic *c, const uint8_t *p,
                                struct classic_out *out)
{
    uint8_t status = p[0];
    uint16_t handle = get_le16(p + 1) & 0x0FFFu;
    struct classic_link *k = by_address(c, p + 3);

    /* SCO and eSCO are voice: nothing here asked for them. */
    if (p[9] != 0x01u) {
        return;
    }

    if (k == 0 || k->state == CLASSIC_UP) {
        /* A connection nobody here asked for: let it go. */
        if (status == 0) {
            uint8_t d[3];

            put_le16(d, handle);
            d[2] = HCI_ERROR_USER_ENDED;
            command(out, HCI_DISCONNECT, d, 3);
        }
        return;
    }

    if (status != 0) {
        if (k->pairing) {
            failed(c, status == HCI_ERROR_PAGE_TIMEOUT ? CLASSIC_WHY_NO_ANSWER
                                                       : CLASSIC_WHY_REFUSED,
                   status, out);
        }
        memset(k, 0, sizeof *k);
        return;
    }

    k->state = CLASSIC_UP;
    k->handle = handle;
    k->encrypted = p[10] != 0;
    news(out, CLASSIC_NEWS_CONNECTED, k->address);

    if (k->pairing) {
        authenticate(c, k, out);
    }
}

/* A device pages us (7.7.4): the one being paired, or one already paired,
 * is let in; any other is turned away. */
static void connection_request(struct classic *c, const uint8_t *p,
                               struct classic_out *out)
{
    const uint8_t *address = p;
    struct classic_link *k;
    uint8_t d[7];

    memcpy(d, address, 6);

    if (p[9] != 0x01u
        || (!pairing_with(c, address) && key_for(c, address) == 0)) {
        d[6] = HCI_ERROR_BAD_ADDRESS;
        command(out, HCI_REJECT_CONNECTION, d, 7);
        news(out, CLASSIC_NEWS_REJECTED, address);
        return;
    }

    k = by_address(c, address);
    if (k == 0) {
        k = new_link(c, address, CLASSIC_ACCEPTING);
    }
    if (k == 0 || k->state == CLASSIC_UP) {
        d[6] = HCI_ERROR_NO_RESOURCES;
        command(out, HCI_REJECT_CONNECTION, d, 7);
        return;
    }

    /* Our page and theirs crossed: theirs is taken, ours forgotten. */
    k->state = CLASSIC_ACCEPTING;
    k->pairing = pairing_with(c, address);
    d[6] = ROLE_CENTRAL;
    command(out, HCI_ACCEPT_CONNECTION, d, 7);
}

/* A frame waiting for a link that went: dropped, without its buffers. */
static void drop_frames(struct classic *c, uint16_t handle)
{
    struct classic_frame keep[CLASSIC_TX];
    unsigned i, n = 0;

    for (i = 0; i < c->tx_count; i++) {
        const struct classic_frame *f = &c->tx[(c->tx_head + i) % CLASSIC_TX];

        if (f->handle != handle) {
            keep[n++] = *f;
        }
    }

    c->tx_head = 0;
    c->tx_count = n;
    memcpy(c->tx, keep, n * sizeof keep[0]);
}

static void disconnected(struct classic *c, const uint8_t *p,
                         struct classic_out *out)
{
    struct classic_link *k = by_handle(c, get_le16(p + 1) & 0x0FFFu);

    if (p[0] != 0 || k == 0) {
        return;
    }

    release(k, out);

    /* What it still had in flight is the controller's no more (4.3). */
    c->acl_free = (uint16_t)(c->acl_free + k->in_flight > c->acl_packets
                             ? c->acl_packets : c->acl_free + k->in_flight);
    drop_frames(c, k->handle);

    if (k->pairing) {
        failed(c, CLASSIC_WHY_GONE, p[3], out);
    }

    out->status = p[3];
    news(out, CLASSIC_NEWS_DISCONNECTED, k->address);
    memset(k, 0, sizeof *k);
}

static void authenticated(struct classic *c, const uint8_t *p,
                          struct classic_out *out)
{
    struct classic_link *k = by_handle(c, get_le16(p + 1) & 0x0FFFu);
    uint8_t d[3];

    if (k == 0) {
        return;
    }

    k->authenticating = false;

    if (p[0] != 0) {
        if (k->pairing) {
            failed(c, p[0] == HCI_ERROR_AUTH_FAILURE ? CLASSIC_WHY_PASSKEY
                                                     : CLASSIC_WHY_AUTHENTICATION,
                   p[0], out);
        }
        /* A key the device no longer has is no key at all. */
        if (p[0] == HCI_ERROR_KEY_MISSING) {
            forget_key(c, k->address);
        }
        disconnect(k, HCI_ERROR_AUTH_FAILURE, out);
        return;
    }

    k->authenticated = true;

    if (k->encrypted) {
        return;
    }

    if (k->pairing) {
        c->pair.state = CLASSIC_PAIR_ENCRYPTING;
    }
    put_le16(d, k->handle);
    d[2] = 0x01;
    command(out, HCI_SET_ENCRYPTION, d, 3);
}

static void encryption(struct classic *c, const uint8_t *p,
                       struct classic_out *out)
{
    struct classic_link *k = by_handle(c, get_le16(p + 1) & 0x0FFFu);
    struct l2cap_out *l = &c->scratch[0];

    if (k == 0) {
        return;
    }

    if (p[0] != 0 || p[3] == 0) {
        k->encrypted = false;
        if (k->pairing) {
            failed(c, CLASSIC_WHY_ENCRYPTION, p[0], out);
        }
        disconnect(k, HCI_ERROR_AUTH_FAILURE, out);
        return;
    }

    /* Encryption needs authentication, so a link a device encrypted is
     * authenticated whoever asked. */
    k->encrypted = true;
    k->authenticated = true;
    k->authenticating = false;
    news(out, CLASSIC_NEWS_ENCRYPTED, k->address);

    l2cap_out_clear(l);
    l2cap_secured(&k->l2, l);

    if (k->pairing && pairing_with(c, k->address)) {
        c->pair.state = CLASSIC_PAIR_CHANNELS;
        /* Unless the keyboard has begun opening it itself. */
        if (!l2cap_has_psm(&k->l2, L2CAP_PSM_HID_CONTROL)) {
            (void)l2cap_connect(&k->l2, L2CAP_PSM_HID_CONTROL, l);
        }
    }

    l2cap_said(c, k, l, out);
}

/* Number Of Completed Packets (7.7.19): buffers back, per handle. */
static void completed(struct classic *c, const struct hci_event *e)
{
    unsigned n = e->params[0], i;

    if (e->length != 1u + 4u * n) {
        c->events_refused++;
        return;
    }

    for (i = 0; i < n; i++) {
        struct classic_link *k = by_handle(c, get_le16(e->params + 1 + 4 * i)
                                              & 0x0FFFu);
        unsigned done = get_le16(e->params + 3 + 4 * i);

        if (k == 0) {
            continue;
        }
        if (done > k->in_flight) {
            done = k->in_flight;
        }
        k->in_flight -= done;
        c->acl_free = (uint16_t)(c->acl_free + done > c->acl_packets
                                 ? c->acl_packets : c->acl_free + done);
    }
}

static void link_key_request(struct classic *c, const uint8_t *address,
                             struct classic_out *out)
{
    struct classic_key *k = key_for(c, address);
    uint8_t p[22];

    if (k == 0) {
        to_address(out, HCI_LINK_KEY_NEGATIVE, address);
        return;
    }

    memcpy(p, address, 6);
    memcpy(p + 6, k->key, CLASSIC_LINK_KEY);
    command(out, HCI_LINK_KEY_REPLY, p, sizeof p);
}

static void io_capability_request(struct classic *c, const uint8_t *address,
                                  struct classic_out *out)
{
    uint8_t p[9];

    memcpy(p, address, 6);

    /* Only the device the person asked to pair may pair (7.1.36). */
    if (!pairing_with(c, address)) {
        p[6] = HCI_ERROR_PAIRING_REFUSED;
        command(out, HCI_IO_CAPABILITY_NEGATIVE, p, 7);
        return;
    }

    p[6] = HCI_IO_DISPLAY_ONLY;
    p[7] = 0x00;                            /* no out-of-band data */
    p[8] = HCI_AUTH_MITM_GENERAL;
    command(out, HCI_IO_CAPABILITY_REPLY, p, sizeof p);
}

/* The parameters each event this reads must have, at least. */
static unsigned needs(uint8_t code)
{
    switch (code) {
    case HCI_EVENT_CONNECTION_COMPLETE:  return 11;
    case HCI_EVENT_CONNECTION_REQUEST:   return 10;
    case HCI_EVENT_DISCONNECTED:         return 4;
    case HCI_EVENT_AUTH_COMPLETE:        return 3;
    case HCI_EVENT_ENCRYPTION_CHANGE:    return 4;
    case HCI_EVENT_COMPLETED_PACKETS:    return 1;
    case HCI_EVENT_PIN_CODE_REQUEST:     return 6;
    case HCI_EVENT_LINK_KEY_REQUEST:     return 6;
    case HCI_EVENT_LINK_KEY:             return 23;
    case HCI_EVENT_IO_CAPABILITY_REQUEST:  return 6;
    case HCI_EVENT_IO_CAPABILITY_RESPONSE: return 9;
    case HCI_EVENT_USER_CONFIRM_REQUEST: return 10;
    case HCI_EVENT_USER_PASSKEY_REQUEST: return 6;
    case HCI_EVENT_PAIRING_COMPLETE:     return 7;
    case HCI_EVENT_PASSKEY_NOTIFICATION: return 10;
    case HCI_EVENT_KEYPRESS:             return 7;
    default:                             return 0;
    }
}

bool classic_event(struct classic *c, const struct hci_event *e,
                   struct classic_out *out)
{
    const uint8_t *p = e->params;
    unsigned need = needs(e->code);

    if (need == 0) {
        return false;
    }
    if (e->length < need) {
        c->events_refused++;
        return true;
    }

    switch (e->code) {
    case HCI_EVENT_CONNECTION_COMPLETE:
        connection_complete(c, p, out);
        break;

    case HCI_EVENT_CONNECTION_REQUEST:
        connection_request(c, p, out);
        break;

    case HCI_EVENT_DISCONNECTED:
        disconnected(c, p, out);
        break;

    case HCI_EVENT_AUTH_COMPLETE:
        authenticated(c, p, out);
        break;

    case HCI_EVENT_ENCRYPTION_CHANGE:
        encryption(c, p, out);
        break;

    case HCI_EVENT_COMPLETED_PACKETS:
        completed(c, e);
        break;

    case HCI_EVENT_PIN_CODE_REQUEST:
        to_address(out, HCI_PIN_CODE_NEGATIVE, p);
        if (pairing_with(c, p)) {
            failed(c, CLASSIC_WHY_LEGACY, 0, out);
        }
        break;

    case HCI_EVENT_LINK_KEY_REQUEST:
        link_key_request(c, p, out);
        break;

    case HCI_EVENT_LINK_KEY:
        /* The key the pairing made (7.7.24): kept, for the device being
         * paired only - a key nobody asked for is not trusted. */
        if (pairing_with(c, p) || key_for(c, p) != 0) {
            keep_key(c, p, p + 6, p[22]);
            out->key_type = p[22];
            news(out, CLASSIC_NEWS_PAIRED, p);
        }
        break;

    case HCI_EVENT_IO_CAPABILITY_REQUEST:
        io_capability_request(c, p, out);
        break;

    case HCI_EVENT_IO_CAPABILITY_RESPONSE:
        if (pairing_with(c, p)) {
            c->pair.remote_io = p[6];
        }
        break;

    case HCI_EVENT_USER_CONFIRM_REQUEST:
        /* Numeric comparison with nothing to compare on our side: Just
         * Works, for the device being paired (Volume 3 Part C 5.2.2.6). */
        to_address(out, pairing_with(c, p) ? HCI_USER_CONFIRM_REPLY
                                           : HCI_USER_CONFIRM_NEGATIVE, p);
        break;

    case HCI_EVENT_USER_PASSKEY_REQUEST:
        /* We said DisplayOnly: we never type a passkey. */
        to_address(out, HCI_USER_PASSKEY_NEGATIVE, p);
        break;

    case HCI_EVENT_PAIRING_COMPLETE:
        if (p[0] != 0 && pairing_with(c, p + 1)) {
            failed(c, p[0] == HCI_ERROR_AUTH_FAILURE ? CLASSIC_WHY_PASSKEY
                                                     : CLASSIC_WHY_AUTHENTICATION,
                   p[0], out);
        }
        break;

    case HCI_EVENT_PASSKEY_NOTIFICATION:
        if (pairing_with(c, p)) {
            c->pair.state = CLASSIC_PAIR_PASSKEY;
            c->pair.passkey = get_le32(p + 6);
            c->pair.typed = 0;
            news(out, CLASSIC_NEWS_PASSKEY, p);
        }
        break;

    case HCI_EVENT_KEYPRESS:
        if (pairing_with(c, p)) {
            switch (p[6]) {
            case HCI_KEYPRESS_STARTED:
            case HCI_KEYPRESS_CLEARED:
                c->pair.typed = 0;
                break;
            case HCI_KEYPRESS_ENTERED:
                c->pair.typed = (uint8_t)(c->pair.typed < 16u
                                          ? c->pair.typed + 1u : 16u);
                break;
            case HCI_KEYPRESS_ERASED:
                c->pair.typed = (uint8_t)(c->pair.typed > 0u
                                          ? c->pair.typed - 1u : 0u);
                break;
            default:
                break;
            }
            news(out, CLASSIC_NEWS_KEYPRESS, p);
        }
        break;

    default:
        break;
    }

    return true;
}

bool classic_answered(struct classic *c, const struct hci_answer *a,
                      struct classic_out *out)
{
    unsigned i;

    switch (a->opcode) {
    case HCI_CREATE_CONNECTION:
    case HCI_ACCEPT_CONNECTION:
        /* Refused before it began: the link that waited for it is free.
         * Command Status carries no address, and only one page waits at a
         * time - the pairing's - or one accept. */
        if (a->status == 0) {
            return true;
        }
        for (i = 0; i < CLASSIC_LINKS; i++) {
            struct classic_link *k = &c->link[i];

            if (k->state == (a->opcode == HCI_CREATE_CONNECTION
                             ? CLASSIC_PAGING : CLASSIC_ACCEPTING)) {
                if (k->pairing) {
                    failed(c, CLASSIC_WHY_REFUSED, a->status, out);
                }
                memset(k, 0, sizeof *k);
                break;
            }
        }
        return true;

    case HCI_AUTH_REQUESTED:
    case HCI_SET_ENCRYPTION:
        if (a->status != 0) {
            failed(c, a->opcode == HCI_AUTH_REQUESTED
                      ? CLASSIC_WHY_AUTHENTICATION : CLASSIC_WHY_ENCRYPTION,
                   a->status, out);
        }
        return true;

    case HCI_DISCONNECT:
    case HCI_REJECT_CONNECTION:
    case HCI_LINK_KEY_REPLY:
    case HCI_LINK_KEY_NEGATIVE:
    case HCI_PIN_CODE_NEGATIVE:
    case HCI_IO_CAPABILITY_REPLY:
    case HCI_IO_CAPABILITY_NEGATIVE:
    case HCI_USER_CONFIRM_REPLY:
    case HCI_USER_CONFIRM_NEGATIVE:
    case HCI_USER_PASSKEY_NEGATIVE:
    case HCI_WRITE_SCAN_ENABLE:
    case HCI_WRITE_SSP_MODE:
        return true;

    default:
        return false;
    }
}

/*------------------------------------------------------------------- ACL */

void classic_acl(struct classic *c, const uint8_t *packet, unsigned length,
                 struct classic_out *out)
{
    struct hci_acl p;
    struct classic_link *k;
    struct l2cap_out *l = &c->scratch[0];

    if (!hci_decode_acl(packet, length, &p)
        || (k = by_handle(c, p.handle)) == 0) {
        c->acl_refused++;
        return;
    }

    switch (hci_acl_assemble(&k->rx, &p)) {
    case HCI_ACL_WHOLE:
        l2cap_out_clear(l);
        l2cap_input(&k->l2, k->rx.bytes, k->rx.have, l);
        l2cap_said(c, k, l, out);
        break;
    case HCI_ACL_REFUSED:
        c->acl_refused++;
        break;
    default:
        break;
    }
}

unsigned classic_next_acl(struct classic *c, uint8_t *out, unsigned room)
{
    struct classic_frame *f;
    struct classic_link *k;
    unsigned piece, n;

    if (c->tx_count == 0 || c->acl_free == 0 || c->acl_length == 0) {
        return 0;
    }

    f = &c->tx[c->tx_head];
    piece = f->length - f->sent;
    if (piece > c->acl_length) {
        piece = c->acl_length;
    }

    n = hci_acl_build(out, room, f->handle,
                      f->sent == 0 ? HCI_ACL_START_NO_FLUSH : HCI_ACL_CONTINUE,
                      f->bytes + f->sent, piece);
    if (n == 0) {
        return 0;
    }

    f->sent = (uint16_t)(f->sent + piece);
    c->acl_free--;

    k = by_handle(c, f->handle);
    if (k != 0) {
        k->in_flight++;
    }

    if (f->sent == f->length) {
        c->tx_head = (c->tx_head + 1u) % CLASSIC_TX;
        c->tx_count--;
    }

    return n;
}
