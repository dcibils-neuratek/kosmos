/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * btsim's LE mouse: connected, paired as the responder, and served by GATT.
 * `btsim.h` says what. The sections are the Core specification's: Volume 4
 * Part E for HCI, Volume 3 Part H for SMP, Parts F and G for ATT and GATT.
 */

#include "btsim.h"

#include <string.h>

#include "hci_decode.h"
#include "gap_decode.h"
#include "classic.h"
#include "smp_crypto.h"
#include "../../include/bytes.h"
#include "../../include/hciring.h"

/* F2:4B:53:4D:58:33, random static: the two top bits set. */
const uint8_t btsim_le_address[6] = { 0x33, 0x58, 0x4D, 0x53, 0x4B, 0xF2 };

/* What it answers: LE's commands, and Disconnect for its handle. */
#define CMD_DISCONNECT          0x0406u
#define CMD_LE_READ_BUFFER_SIZE 0x2002u
#define CMD_LE_CREATE           0x200Du
#define CMD_LE_CANCEL           0x200Eu
#define CMD_LE_CLEAR_LIST       0x2010u
#define CMD_LE_ADD_LIST         0x2011u
#define CMD_LE_ENCRYPT          0x2019u

#define EVENT_LE_META           0x3Eu
#define EVENT_DISCONNECTED      0x05u
#define EVENT_ENCRYPTION        0x08u
#define EVENT_COMPLETED         0x13u

#define STATUS_UNKNOWN_ID       0x02u
#define STATUS_KEY_MISSING      0x06u
#define STATUS_DISALLOWED       0x0Cu
#define STATUS_FULL             0x07u   /* Memory Capacity Exceeded */

#define CID_ATT                 0x0004u
#define CID_SIGNAL              0x0005u
#define CID_SMP                 0x0006u
#define ATT_MTU_SIM             23u

/* Its SMP, as the responder. */
enum { PAIR_IDLE, PAIR_FEATURES, PAIR_KEYS, PAIR_CONFIRM, PAIR_RANDOM,
       PAIR_CHECK, PAIR_DONE, PAIR_FAILED };

/* Its fixed private key, which only a simulator would have. */
static const uint8_t PRIVATE[32] = {
    0x1C, 0x6F, 0x53, 0x2E, 0x88, 0x04, 0x71, 0x3B, 0x52, 0x9D, 0xE0, 0x17,
    0x46, 0xA5, 0x0B, 0x93, 0x6E, 0x21, 0xC8, 0x74, 0x3F, 0xD2, 0x58, 0x0A,
    0xB7, 0x64, 0x19, 0xEC, 0x35, 0x80, 0x4D, 0x26,
};

/*
 * Its attributes (G 3): the GAP service and its name, then HID's - its
 * information, Report Map, one input report with its configuration and
 * reference, and protocol mode. Reading the HID service's wants an
 * encrypted link, as HOGP 1.0 4.1 asks.
 */
enum {
    H_GAP = 1, H_NAME_DECL, H_NAME,
    H_HID, H_INFO_DECL, H_INFO, H_MAP_DECL, H_MAP, H_REPORT_DECL, H_REPORT,
    H_CCCD, H_REFERENCE, H_MODE_DECL, H_MODE, H_LAST = H_MODE,
};

/* Three buttons, X and Y in twelve bits each, and a wheel: no report ID. */
static const uint8_t MAP[] = {
    0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x09, 0x01, 0xA1, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x03, 0x15, 0x00, 0x25, 0x01,
    0x95, 0x03, 0x75, 0x01, 0x81, 0x02,
    0x95, 0x01, 0x75, 0x05, 0x81, 0x01,
    0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x16, 0x01, 0xF8, 0x26, 0xFF, 0x07,
    0x75, 0x0C, 0x95, 0x02, 0x81, 0x06,
    0x09, 0x38, 0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x01, 0x81, 0x06,
    0xC0, 0xC0,
};

struct attribute {
    uint16_t type;
    const uint8_t *value;
    uint8_t length;
};

static const uint8_t V_GAP[] = { 0x00, 0x18 };
static const uint8_t V_NAME_DECL[] = { 0x02, H_NAME, 0x00, 0x00, 0x2A };
static const uint8_t V_NAME[] = "MX Anywhere 3";
static const uint8_t V_HID[] = { 0x12, 0x18 };
static const uint8_t V_INFO_DECL[] = { 0x02, H_INFO, 0x00, 0x4A, 0x2A };
static const uint8_t V_INFO[] = { 0x11, 0x01, 0x00, 0x02 };
static const uint8_t V_MAP_DECL[] = { 0x02, H_MAP, 0x00, 0x4B, 0x2A };
static const uint8_t V_REPORT_DECL[] = { 0x12, H_REPORT, 0x00, 0x4D, 0x2A };
static const uint8_t V_REPORT[5] = { 0 };
static const uint8_t V_REFERENCE[] = { 0x00, 0x01 };     /* no ID, input */
static const uint8_t V_MODE_DECL[] = { 0x06, H_MODE, 0x00, 0x4E, 0x2A };
static const uint8_t V_MODE[] = { 0x01 };                /* report protocol */

static const struct attribute table[H_LAST + 1] = {
    [H_GAP]         = { 0x2800, V_GAP, 2 },
    [H_NAME_DECL]   = { 0x2803, V_NAME_DECL, 5 },
    [H_NAME]        = { 0x2A00, V_NAME, sizeof V_NAME - 1 },
    [H_HID]         = { 0x2800, V_HID, 2 },
    [H_INFO_DECL]   = { 0x2803, V_INFO_DECL, 5 },
    [H_INFO]        = { 0x2A4A, V_INFO, 4 },
    [H_MAP_DECL]    = { 0x2803, V_MAP_DECL, 5 },
    [H_MAP]         = { 0x2A4B, MAP, sizeof MAP },
    [H_REPORT_DECL] = { 0x2803, V_REPORT_DECL, 5 },
    [H_REPORT]      = { 0x2A4D, V_REPORT, 5 },
    [H_CCCD]        = { 0x2902, 0, 2 },
    [H_REFERENCE]   = { 0x2908, V_REFERENCE, 2 },
    [H_MODE_DECL]   = { 0x2803, V_MODE_DECL, 5 },
    [H_MODE]        = { 0x2A4E, V_MODE, 1 },
};

/*------------------------------------------------------------------ the link */

static bool listed(const struct btsim *s)
{
    unsigned i;

    for (i = 0; i < s->accepted; i++) {
        if (s->accept[i][0] == 1u && memcmp(s->accept[i] + 1, btsim_le_address, 6) == 0) {
            return true;
        }
    }
    return false;
}

/* LE Connection Complete (7.7.65.1): as the peripheral, its random address,
 * the interval asked for, and a status. */
static void connection_complete(struct btsim *s, uint8_t status)
{
    uint8_t p[19];

    memset(p, 0, sizeof p);
    p[0] = 0x01;
    p[1] = status;
    if (status == 0) {
        put_le16(p + 2, BTSIM_LE_HANDLE);
        p[4] = 0x00;                        /* the host is the central */
        p[5] = 0x01;
        memcpy(p + 6, btsim_le_address, 6);
        put_le16(p + 12, 0x0006);
        put_le16(p + 16, 0x00C8);
    }
    btsim_event(s, EVENT_LE_META, p, sizeof p);
}

/* A frame to the host, in pieces of LE's 27 bytes. */
static void to_host(struct btsim *s, uint16_t cid, const uint8_t *data,
                 unsigned length)
{
    uint8_t f[80], packet[5 + BTSIM_LE_ACL_LENGTH];
    unsigned at = 0;

    if (4u + length > sizeof f) {
        s->dropped++;
        return;
    }
    put_le16(f, (uint16_t)length);
    put_le16(f + 2, cid);
    memcpy(f + 4, data, length);
    length += 4u;

    while (at < length) {
        unsigned n = length - at < BTSIM_LE_ACL_LENGTH ? length - at
                                                       : BTSIM_LE_ACL_LENGTH;

        packet[0] = HCI_PACKET_ACL;
        put_le16(packet + 1, (uint16_t)(BTSIM_LE_HANDLE | (at == 0 ? 2u : 1u) << 12));
        put_le16(packet + 3, (uint16_t)n);
        memcpy(packet + 5, f + at, n);
        btsim_queue(s, packet, 5u + n);
        at += n;
    }
}

/* Connected: a fresh link, and at once a Connection Parameter Update
 * Request of its own (Volume 3 Part A 4.20), as LE mice send. */
static void link_up(struct btsim *s)
{
    struct btsim_le *d = &s->le;
    static const uint8_t update[12] = {
        0x12, 0x01, 8, 0, 0x06, 0x00, 0x0C, 0x00, 0x00, 0x00, 0x2C, 0x01,
    };

    s->initiating = false;
    d->connected = true;
    d->encrypted = false;
    d->smp = PAIR_IDLE;
    d->cccd = 0;
    d->update_answered = false;
    memset(&d->rx, 0, sizeof d->rx);
    connection_complete(s, 0);
    to_host(s, CID_SIGNAL, update, sizeof update);
}

static void gone(struct btsim *s, uint8_t reason)
{
    uint8_t p[4];

    p[0] = 0;
    put_le16(p + 1, BTSIM_LE_HANDLE);
    p[3] = reason;
    btsim_event(s, EVENT_DISCONNECTED, p, 4);
    s->le.connected = false;
    s->le.encrypted = false;
}

/* Whether a connection the host has waiting reaches it now. */
static void reach(struct btsim *s, bool to_it_by_address)
{
    if (s->initiating && !s->le.connected && !s->le.asleep
        && (to_it_by_address || (s->initiating_list && listed(s)))) {
        link_up(s);
    }
}

void btsim_le_start(struct btsim *s)
{
    struct btsim_le keep = s->le;

    memset(&s->le, 0, sizeof s->le);
    s->le.io = keep.io;
    s->le.paired = keep.paired;
    memcpy(s->le.ltk, keep.ltk, 16);
    s->le.encryptions = keep.encryptions;
    s->le.refused_ltks = keep.refused_ltks;
    s->accepted = 0;
    s->initiating = s->initiating_list = false;
}

bool btsim_le_wake(struct btsim *s)
{
    if (!s->le.asleep || s->le.connected) {
        return false;
    }
    s->le.asleep = false;
    reach(s, false);
    return true;
}

/*------------------------------------------------------------------- SMP */

static void turn(uint8_t *to, const uint8_t *from, unsigned n)
{
    unsigned i;

    for (i = 0; i < n; i++) {
        to[i] = from[n - 1u - i];
    }
}

static void smp_send16(struct btsim *s, uint8_t code, const uint8_t v[16])
{
    uint8_t p[17];

    p[0] = code;
    turn(p + 1, v, 16);
    to_host(s, CID_SMP, p, 17);
}

static void smp_fail(struct btsim *s, uint8_t reason)
{
    uint8_t p[2] = { 0x05, reason };

    s->le.smp = PAIR_FAILED;
    s->le.pairing_failed = reason;
    to_host(s, CID_SMP, p, 2);
}

static bool passkey_entry(const struct btsim_le *d)
{
    return d->io == 0x02u || d->io == 0x04u;
}

static uint8_t z_now(const struct btsim_le *d)
{
    return passkey_entry(d) ? (uint8_t)(0x80u | (d->passkey >> d->round & 1u)) : 0;
}

/* Its nonce for this round, made from the round: a simulator's. */
static void nonce(struct btsim_le *d)
{
    unsigned i;

    for (i = 0; i < 16; i++) {
        d->nb[i] = (uint8_t)(0xA5u ^ (i * 29u) ^ (d->round * 7u));
    }
}

/* Its confirm, Cb = f4(PKbx, PKax, Nb, z) (2.3.5.6.2, 2.3.5.6.3). */
static void confirm(struct btsim *s)
{
    struct btsim_le *d = &s->le;
    uint8_t cb[16];

    nonce(d);
    smp_f4(d->pk, d->pk_host, d->nb, z_now(d), cb);
    smp_send16(s, 0x03, cb);
}

/* The host's public address and its own, as f5 and f6 take them. */
static void addresses(uint8_t a[7], uint8_t b[7])
{
    a[0] = 0;
    turn(a + 1, btsim_address, 6);
    b[0] = 1;
    turn(b + 1, btsim_le_address, 6);
}

static void r_value(const struct btsim_le *d, uint8_t r[16])
{
    uint32_t p = passkey_entry(d) ? d->passkey : 0;

    memset(r, 0, 16);
    r[12] = (uint8_t)(p >> 24);
    r[13] = (uint8_t)(p >> 16);
    r[14] = (uint8_t)(p >> 8);
    r[15] = (uint8_t)p;
}

/* The host's DHKey check, checked; its own sent, and the LTK kept. */
static void dhkey_check(struct btsim *s, const uint8_t *p)
{
    struct btsim_le *d = &s->le;
    uint8_t a[7], b[7], r[16], io[3], mackey[16], ltk[16], e[16], got[16];

    addresses(a, b);
    smp_f5(d->dhkey, d->na, d->nb, a, b, mackey, ltk);
    r_value(d, r);
    io[0] = d->preq[3];
    io[1] = d->preq[2];
    io[2] = d->preq[1];
    smp_f6(mackey, d->na, d->nb, r, io, a, b, e);
    turn(got, p + 1, 16);
    if (memcmp(e, got, 16) != 0) {
        smp_fail(s, 0x0B);
        return;
    }
    io[0] = d->pres[3];
    io[1] = d->pres[2];
    io[2] = d->pres[1];
    smp_f6(mackey, d->nb, d->na, r, io, b, a, e);
    smp_send16(s, 0x0D, e);
    turn(d->ltk, ltk, 16);
    d->paired = true;
    d->smp = PAIR_DONE;
}

/* Its user types the passkey: keypresses said, and a held confirm
 * answered. */
static void typed(struct btsim *s)
{
    struct btsim_le *d = &s->le;
    uint8_t k[2] = { 0x0E, 1 };
    unsigned i;

    if ((d->preq[3] & d->pres[3] & 0x10u) != 0) {
        for (i = 0; i < 6; i++) {
            to_host(s, CID_SMP, k, 2);
        }
    }
    if (d->ca_waiting) {
        d->ca_waiting = false;
        confirm(s);
        d->smp = PAIR_RANDOM;
    }
}

void btsim_le_type(struct btsim *s, uint32_t passkey)
{
    s->le.passkey = passkey;
    s->le.typed = true;
    if (s->le.connected && passkey_entry(&s->le)
        && s->le.smp >= PAIR_FEATURES && s->le.smp < PAIR_DONE) {
        typed(s);
    }
}

static void smp(struct btsim *s, const uint8_t *p, unsigned n)
{
    struct btsim_le *d = &s->le;
    uint8_t out[65], ca[16];

    if (n == 0) {
        return;
    }
    switch (p[0]) {
    case 0x01:                              /* Pairing Request */
        if (n != 7u) {
            smp_fail(s, 0x0A);
            return;
        }
        memcpy(d->preq, p, 7);
        d->pres[0] = 0x02;
        d->pres[1] = d->io;
        d->pres[2] = 0;
        d->pres[3] = (uint8_t)(0x01u | 0x08u | (passkey_entry(d) ? 0x14u : 0u));
        d->pres[4] = 16;
        d->pres[5] = 0;
        d->pres[6] = 0;
        d->round = 0;
        d->typed = false;
        d->smp = PAIR_FEATURES;
        to_host(s, CID_SMP, d->pres, 7);
        return;

    case 0x0C:                              /* Public Key */
        if (d->smp != PAIR_FEATURES || n != 65u) {
            break;
        }
        turn(d->pk_host, p + 1, 32);
        turn(d->pk_host + 32, p + 33, 32);
        {
            uint8_t priv[32];

            memcpy(priv, PRIVATE, 32);
            smp_public_key(priv, d->pk);
            if (!smp_dhkey(priv, d->pk_host, d->dhkey)) {
                smp_fail(s, 0x0B);
                return;
            }
        }
        out[0] = 0x0C;
        turn(out + 1, d->pk, 32);
        turn(out + 33, d->pk + 32, 32);
        to_host(s, CID_SMP, out, 65);
        d->smp = PAIR_KEYS;
        if (!passkey_entry(d)) {
            confirm(s);
            d->smp = PAIR_RANDOM;
        }
        return;

    case 0x03:                              /* Pairing Confirm, Passkey Entry */
        if (d->smp != PAIR_KEYS || n != 17u || !passkey_entry(d)) {
            break;
        }
        turn(d->ca, p + 1, 16);
        if (!d->typed) {
            d->ca_waiting = true;
            return;
        }
        confirm(s);
        d->smp = PAIR_RANDOM;
        return;

    case 0x04:                              /* Pairing Random */
        if (d->smp != PAIR_RANDOM || n != 17u) {
            break;
        }
        turn(d->na, p + 1, 16);
        if (passkey_entry(d)) {
            smp_f4(d->pk_host, d->pk, d->na, z_now(d), ca);
            if (memcmp(ca, d->ca, 16) != 0) {
                smp_fail(s, 0x04);
                return;
            }
        }
        smp_send16(s, 0x04, d->nb);
        d->smp = passkey_entry(d) && ++d->round < 20u ? PAIR_KEYS : PAIR_CHECK;
        return;

    case 0x0D:                              /* DHKey Check */
        if (d->smp != PAIR_CHECK || n != 17u) {
            break;
        }
        dhkey_check(s, p);
        return;

    case 0x05:                              /* Pairing Failed */
        d->smp = PAIR_FAILED;
        d->pairing_failed = n >= 2u ? p[1] : 0;
        return;

    default:
        break;
    }
    smp_fail(s, 0x08);
}

/*------------------------------------------------------------- ATT server */

static void att_error(struct btsim *s, uint8_t op, uint16_t handle, uint8_t code)
{
    uint8_t e[5];

    e[0] = 0x01;
    e[1] = op;
    put_le16(e + 2, handle);
    e[4] = code;
    to_host(s, CID_ATT, e, 5);
}

static const uint8_t *value_of(const struct btsim *s, uint16_t h, uint8_t cccd[2])
{
    if (h == H_CCCD) {
        put_le16(cccd, s->le.cccd);
        return cccd;
    }
    return table[h].value;
}

/* The end of the service whose declaration is at `h`. */
static uint16_t group_end(uint16_t h)
{
    uint16_t at;

    for (at = (uint16_t)(h + 1u); at <= H_LAST; at++) {
        if (table[at].type == 0x2800) {
            return (uint16_t)(at - 1u);
        }
    }
    return 0xFFFF;
}

/* Reading the HID service's attributes wants an encrypted link: Insufficient
 * Authentication when it is not paired, Insufficient Encryption when it is. */
static bool readable(struct btsim *s, uint8_t op, uint16_t h)
{
    if (h >= H_INFO_DECL && !s->le.encrypted) {
        att_error(s, op, h, s->le.paired ? 0x0F : 0x05);
        return false;
    }
    return true;
}

/* Its movement and its left button, as notifications of the input report:
 * buttons, X and Y in twelve bits, the wheel. */
static void notify(struct btsim *s, uint8_t buttons, int dx, int dy, int wheel)
{
    uint8_t n[8];
    unsigned x = (unsigned)dx & 0xFFFu, y = (unsigned)dy & 0xFFFu;

    n[0] = 0x1B;
    put_le16(n + 1, H_REPORT);
    n[3] = buttons;
    n[4] = (uint8_t)x;
    n[5] = (uint8_t)(x >> 8 | (y & 0x0Fu) << 4);
    n[6] = (uint8_t)(y >> 4);
    n[7] = (uint8_t)wheel;
    to_host(s, CID_ATT, n, 8);
    s->le.notifications++;
}

static void find_value(struct btsim *s, const uint8_t *p, unsigned n)
{
    uint16_t start = get_le16(p + 1), end = get_le16(p + 3), h;
    uint8_t out[ATT_MTU_SIM];
    unsigned at = 1;

    out[0] = 0x07;
    for (h = start; n >= 7u && h <= end && h <= H_LAST && at + 4u <= ATT_MTU_SIM; h++) {
        const struct attribute *a = &table[h];

        if (h != 0 && a->type == get_le16(p + 5) && a->length == n - 7u
            && memcmp(a->value, p + 7, n - 7u) == 0) {
            put_le16(out + at, h);
            put_le16(out + at + 2, group_end(h));
            at += 4;
        }
    }
    if (at == 1) {
        att_error(s, p[0], start, 0x0A);
        return;
    }
    to_host(s, CID_ATT, out, at);
}

static void by_type(struct btsim *s, const uint8_t *p, unsigned n)
{
    uint16_t start = get_le16(p + 1), end = get_le16(p + 3), h;
    uint8_t out[ATT_MTU_SIM], cccd[2];
    unsigned at = 2, each = 0;

    out[0] = 0x09;
    for (h = start; n == 7u && h <= end && h <= H_LAST; h++) {
        const struct attribute *a = &table[h];

        if (h == 0 || a->type != get_le16(p + 5)) {
            continue;
        }
        if (!readable(s, p[0], h)) {
            return;
        }
        if (each == 0) {
            each = 2u + a->length;
        }
        if (2u + a->length != each || at + each > ATT_MTU_SIM) {
            break;
        }
        put_le16(out + at, h);
        memcpy(out + at + 2, value_of(s, h, cccd), a->length);
        at += each;
    }
    if (each == 0) {
        att_error(s, p[0], start, 0x0A);
        return;
    }
    out[1] = (uint8_t)each;
    to_host(s, CID_ATT, out, at);
}

static void find_info(struct btsim *s, const uint8_t *p)
{
    uint16_t start = get_le16(p + 1), end = get_le16(p + 3), h;
    uint8_t out[ATT_MTU_SIM];
    unsigned at = 2;

    out[0] = 0x05;
    out[1] = 0x01;                          /* 16-bit UUIDs */
    for (h = start; h != 0 && h <= end && h <= H_LAST && at + 4u <= ATT_MTU_SIM; h++) {
        put_le16(out + at, h);
        put_le16(out + at + 2, table[h].type);
        at += 4;
    }
    if (at == 2) {
        att_error(s, p[0], start, 0x0A);
        return;
    }
    to_host(s, CID_ATT, out, at);
}

static void read_value(struct btsim *s, const uint8_t *p, unsigned n)
{
    uint16_t h = get_le16(p + 1), offset = n >= 5u ? get_le16(p + 3) : 0;
    uint8_t out[ATT_MTU_SIM], cccd[2];
    unsigned length;

    if (h == 0 || h > H_LAST) {
        att_error(s, p[0], h, 0x01);        /* Invalid Handle */
        return;
    }
    if (!readable(s, p[0], h)) {
        return;
    }
    if (offset > table[h].length) {
        att_error(s, p[0], h, 0x07);
        return;
    }
    length = table[h].length - offset;
    if (length > ATT_MTU_SIM - 1u) {
        length = ATT_MTU_SIM - 1u;
    }
    out[0] = (uint8_t)(p[0] + 1u);
    memcpy(out + 1, value_of(s, h, cccd) + offset, length);
    to_host(s, CID_ATT, out, 1u + length);
}

static void write_value(struct btsim *s, const uint8_t *p, unsigned n)
{
    uint16_t h = get_le16(p + 1);
    uint8_t ok = 0x13;

    if (h != H_CCCD || n != 5u) {
        att_error(s, p[0], h, 0x03);        /* Write Not Permitted */
        return;
    }
    if (!readable(s, p[0], h)) {
        return;
    }
    s->le.cccd = get_le16(p + 3);
    to_host(s, CID_ATT, &ok, 1);
    if (s->le.cccd & 1u) {
        notify(s, 0, BTSIM_MOUSE_DX, BTSIM_MOUSE_DY, 1);
        notify(s, 1, 0, 0, 0);
        notify(s, 0, 0, 0, 0);
    }
}

static void att(struct btsim *s, const uint8_t *p, unsigned n)
{
    if (n == 0) {
        return;
    }
    switch (p[0]) {
    case 0x02:
        if (n == 3u) {
            uint8_t r[3] = { 0x03, ATT_MTU_SIM, 0 };

            to_host(s, CID_ATT, r, 3);
        }
        return;
    case 0x06:
        if (n >= 9u) {
            find_value(s, p, n);
            return;
        }
        break;
    case 0x08:
        if (n == 7u) {
            by_type(s, p, n);
            return;
        }
        break;
    case 0x04:
        if (n == 5u) {
            find_info(s, p);
            return;
        }
        break;
    case 0x0A:
    case 0x0C:
        if (n == (p[0] == 0x0A ? 3u : 5u)) {
            read_value(s, p, n);
            return;
        }
        break;
    case 0x12:
        write_value(s, p, n);
        return;
    default:
        if ((p[0] & 0x40u) != 0 || (p[0] & 1u) != 0) {
            return;                         /* a command or a response */
        }
        break;
    }
    att_error(s, p[0], n >= 3u ? get_le16(p + 1) : 0, 0x06);
}

/*--------------------------------------------------------------- the host */

bool btsim_le_acl(struct btsim *s, const uint8_t *packet, unsigned length)
{
    struct hci_acl a;
    uint8_t done[5];
    unsigned n;

    if (!hci_decode_acl(packet, length, &a) || a.handle != BTSIM_LE_HANDLE
        || !s->le.connected) {
        return false;
    }
    s->acl_taken++;
    done[0] = 1;
    put_le16(done + 1, BTSIM_LE_HANDLE);
    put_le16(done + 3, 1);
    btsim_event(s, EVENT_COMPLETED, done, 5);

    if (a.length > (s->le_shared ? BTSIM_ACL_LENGTH : BTSIM_LE_ACL_LENGTH)
        || hci_acl_assemble(&s->le.rx, &a) != HCI_ACL_WHOLE) {
        return true;
    }
    n = get_le16(s->le.rx.bytes);
    switch (get_le16(s->le.rx.bytes + 2)) {
    case CID_SMP:
        smp(s, s->le.rx.bytes + 4, n);
        break;
    case CID_ATT:
        att(s, s->le.rx.bytes + 4, n);
        break;
    case CID_SIGNAL:
        /* Its update request answered: Connection Parameter Update
         * Response, identifier 1, the result. */
        if (n == 6u && s->le.rx.bytes[4] == 0x13 && s->le.rx.bytes[5] == 1) {
            s->le.update_answered = true;
            s->le.update_result = get_le16(s->le.rx.bytes + 8);
        }
        break;
    default:
        break;
    }
    return true;
}

static void encryption_asked(struct btsim *s, const uint8_t *params)
{
    uint8_t p[4];

    s->le.encryptions++;
    p[1] = (uint8_t)BTSIM_LE_HANDLE;
    p[2] = (uint8_t)(BTSIM_LE_HANDLE >> 8);
    if (!s->le.paired || memcmp(params + 12, s->le.ltk, 16) != 0) {
        s->le.refused_ltks++;
        p[0] = STATUS_KEY_MISSING;
        p[3] = 0;
    } else {
        s->le.encrypted = true;
        p[0] = 0;
        p[3] = 1;
    }
    btsim_event(s, EVENT_ENCRYPTION, p, 4);
}

bool btsim_le_command(struct btsim *s, uint16_t opcode, const uint8_t *params,
                      unsigned length)
{
    uint8_t ret[3];

    switch (opcode) {
    case CMD_LE_READ_BUFFER_SIZE:
        put_le16(ret, s->le_shared ? 0 : BTSIM_LE_ACL_LENGTH);
        ret[2] = s->le_shared ? 0 : BTSIM_LE_ACL_PACKETS;
        btsim_complete(s, opcode, 0, ret, 3);
        return true;

    case CMD_LE_CLEAR_LIST:
    case CMD_LE_ADD_LIST:
        if (s->initiating && s->initiating_list) {
            btsim_complete(s, opcode, STATUS_DISALLOWED, 0, 0);
        } else if (opcode == CMD_LE_CLEAR_LIST) {
            s->accepted = 0;
            btsim_complete(s, opcode, 0, 0, 0);
        } else if (length < 7u || s->accepted == BTSIM_LE_ACCEPT) {
            btsim_complete(s, opcode, STATUS_FULL, 0, 0);
        } else {
            memcpy(s->accept[s->accepted++], params, 7);
            btsim_complete(s, opcode, 0, 0, 0);
        }
        return true;

    case CMD_LE_CREATE:
        if (length < 25u || s->initiating) {
            btsim_taken(s, opcode, STATUS_DISALLOWED);
            return true;
        }
        btsim_taken(s, opcode, 0);
        s->initiating = true;
        s->initiating_list = params[4] == 1u;
        reach(s, params[4] == 0u && params[5] == 1u
                 && memcmp(params + 6, btsim_le_address, 6) == 0);
        return true;

    case CMD_LE_CANCEL:
        if (!s->initiating) {
            btsim_complete(s, opcode, STATUS_DISALLOWED, 0, 0);
            return true;
        }
        btsim_complete(s, opcode, 0, 0, 0);
        s->initiating = false;
        connection_complete(s, STATUS_UNKNOWN_ID);
        return true;

    case CMD_LE_ENCRYPT:
        if (length < 28u || !s->le.connected
            || (get_le16(params) & 0x0FFFu) != BTSIM_LE_HANDLE) {
            btsim_taken(s, opcode, STATUS_UNKNOWN_ID);
            return true;
        }
        btsim_taken(s, opcode, 0);
        encryption_asked(s, params);
        return true;

    case CMD_DISCONNECT:
        if (length < 3u || !s->le.connected
            || (get_le16(params) & 0x0FFFu) != BTSIM_LE_HANDLE) {
            return false;
        }
        btsim_taken(s, opcode, 0);
        gone(s, 0x16);                      /* Terminated by Local Host */
        s->le.asleep = true;
        return true;

    default:
        return false;
    }
}
