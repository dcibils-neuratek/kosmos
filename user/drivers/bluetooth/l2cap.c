/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * L2CAP on one Classic link. `l2cap.h` says what and why; the section
 * numbers are the Core specification's, Volume 3 Part A.
 */

#include "l2cap.h"

#include <string.h>

#include "../../include/bytes.h"

/* Configuration options (5): their types, and the hint bit that says one
 * may be skipped by a side that does not know it. */
#define OPTION_MTU          0x01u
#define OPTION_FLUSH        0x02u
#define OPTION_QOS          0x03u
#define OPTION_RFC          0x04u
#define OPTION_HINT         0x80u

/* Information types (4.10) and the one this answers. */
#define INFO_EXTENDED_FEATURES  0x0002u

void l2cap_start(struct l2cap_link *l)
{
    memset(l, 0, sizeof *l);
    l->next_ident = 1;
}

void l2cap_out_clear(struct l2cap_out *out)
{
    out->frames = 0;
    out->notes = 0;
}

const struct l2cap_channel *l2cap_channel(const struct l2cap_link *l,
                                          uint16_t cid)
{
    unsigned i;

    for (i = 0; i < L2CAP_CHANNELS; i++) {
        if (l->ch[i].state != L2CAP_CLOSED && l->ch[i].local == cid) {
            return &l->ch[i];
        }
    }

    return 0;
}

bool l2cap_has_psm(const struct l2cap_link *l, uint16_t psm)
{
    unsigned i;

    for (i = 0; i < L2CAP_CHANNELS; i++) {
        if (l->ch[i].state != L2CAP_CLOSED && l->ch[i].psm == psm) {
            return true;
        }
    }

    return false;
}

static struct l2cap_channel *by_local(struct l2cap_link *l, uint16_t cid)
{
    return (struct l2cap_channel *)l2cap_channel(l, cid);
}

static struct l2cap_channel *by_remote(struct l2cap_link *l, uint16_t cid)
{
    unsigned i;

    for (i = 0; i < L2CAP_CHANNELS; i++) {
        if (l->ch[i].state != L2CAP_CLOSED && l->ch[i].remote == cid) {
            return &l->ch[i];
        }
    }

    return 0;
}

/* A free channel with a CID of its own: the lowest dynamic one no open
 * channel holds. */
static struct l2cap_channel *claim(struct l2cap_link *l)
{
    struct l2cap_channel *room = 0;
    uint16_t cid = L2CAP_CID_DYNAMIC;
    unsigned i;

    for (i = 0; i < L2CAP_CHANNELS; i++) {
        if (l->ch[i].state == L2CAP_CLOSED) {
            room = &l->ch[i];
            break;
        }
    }

    if (room == 0) {
        return 0;
    }

    while (by_local(l, cid) != 0) {
        cid++;
    }

    memset(room, 0, sizeof *room);
    room->local = cid;
    room->remote_mtu = L2CAP_MTU;
    return room;
}

static uint8_t ident(struct l2cap_link *l)
{
    uint8_t id = l->next_ident;

    /* 0 is not an identifier (4). */
    l->next_ident = (uint8_t)(id == 255u ? 1u : id + 1u);
    return id;
}

static void note(struct l2cap_link *l, struct l2cap_out *out, uint8_t kind,
                 const struct l2cap_channel *c, uint16_t result)
{
    struct l2cap_note *n;

    if (out->notes == L2CAP_OUT_NOTES) {
        l->dropped++;
        return;
    }

    n = &out->note[out->notes++];
    memset(n, 0, sizeof *n);
    n->kind = kind;
    n->cid = c != 0 ? c->local : 0;
    n->psm = c != 0 ? c->psm : 0;
    n->result = result;
}

/* A frame to `cid` holding `length` bytes, into `out`. */
static bool frame(struct l2cap_link *l, struct l2cap_out *out, uint16_t cid,
                  const uint8_t *data, unsigned length)
{
    uint8_t *f;

    if (out->frames == L2CAP_OUT_FRAMES
        || length > L2CAP_OUT_FRAME - L2CAP_HEADER) {
        l->dropped++;
        return false;
    }

    f = out->frame[out->frames];
    put_le16(f, (uint16_t)length);
    put_le16(f + 2, cid);
    if (length != 0) {
        memcpy(f + L2CAP_HEADER, data, length);
    }
    out->length[out->frames++] = L2CAP_HEADER + length;

    return true;
}

/* One signalling command, in a frame of its own (4). */
static bool command(struct l2cap_link *l, struct l2cap_out *out, uint8_t code,
                    uint8_t id, const uint8_t *data, unsigned length)
{
    uint8_t c[L2CAP_OUT_FRAME - L2CAP_HEADER];

    if (length > sizeof c - 4u) {
        l->dropped++;
        return false;
    }

    c[0] = code;
    c[1] = id;
    put_le16(c + 2, (uint16_t)length);
    if (length != 0) {
        memcpy(c + 4, data, length);
    }

    return frame(l, out, L2CAP_CID_SIGNALLING, c, 4u + length);
}

static void reject(struct l2cap_link *l, struct l2cap_out *out, uint8_t id,
                   uint16_t reason, uint16_t local, uint16_t remote)
{
    uint8_t d[6];
    unsigned n = 2;

    put_le16(d, reason);
    if (reason == L2CAP_REJECT_BAD_CID) {
        put_le16(d + 2, local);
        put_le16(d + 4, remote);
        n = 6;
    }
    (void)command(l, out, L2CAP_COMMAND_REJECT, id, d, n);
}

/* Our Configuration Request: our MTU, nothing else (4.4, 5.1). */
static void configure(struct l2cap_link *l, struct l2cap_channel *c,
                      struct l2cap_out *out)
{
    uint8_t d[8];

    put_le16(d, c->remote);
    put_le16(d + 2, 0);                     /* no continuation */
    d[4] = OPTION_MTU;
    d[5] = 2;
    put_le16(d + 6, L2CAP_MTU);

    c->state = L2CAP_CONFIG;
    c->ident = ident(l);
    (void)command(l, out, L2CAP_CONFIGURE_REQUEST, c->ident, d, sizeof d);
}

static void opened_if_done(struct l2cap_link *l, struct l2cap_channel *c,
                           struct l2cap_out *out)
{
    if (c->state == L2CAP_CONFIG && c->ours_done && c->theirs_done) {
        c->state = L2CAP_OPEN;
        note(l, out, L2CAP_NOTE_OPEN, c, 0);
    }
}

static void close_channel(struct l2cap_link *l, struct l2cap_channel *c,
                          struct l2cap_out *out, uint16_t result)
{
    note(l, out, L2CAP_NOTE_CLOSED, c, result);
    memset(c, 0, sizeof *c);
}

uint16_t l2cap_connect(struct l2cap_link *l, uint16_t psm,
                       struct l2cap_out *out)
{
    struct l2cap_channel *c = claim(l);
    uint8_t d[4];

    if (c == 0) {
        return 0;
    }

    c->psm = psm;
    c->initiator = true;
    c->state = L2CAP_WAIT_CONNECT;
    c->ident = ident(l);

    put_le16(d, psm);
    put_le16(d + 2, c->local);

    if (!command(l, out, L2CAP_CONNECTION_REQUEST, c->ident, d, sizeof d)) {
        memset(c, 0, sizeof *c);
        return 0;
    }

    return c->local;
}

static void connection_response(struct l2cap_link *l, struct l2cap_out *out,
                                uint8_t id, uint16_t dcid, uint16_t scid,
                                uint16_t result, uint16_t status)
{
    uint8_t d[8];

    put_le16(d, dcid);
    put_le16(d + 2, scid);
    put_le16(d + 4, result);
    put_le16(d + 6, status);
    (void)command(l, out, L2CAP_CONNECTION_RESPONSE, id, d, sizeof d);
}

/* A device asks for a channel (4.2). */
static void connection_request(struct l2cap_link *l, struct l2cap_out *out,
                               uint8_t id, const uint8_t *d)
{
    uint16_t psm = get_le16(d), scid = get_le16(d + 2);
    struct l2cap_channel *c;

    if (psm != L2CAP_PSM_HID_CONTROL && psm != L2CAP_PSM_HID_INTERRUPT) {
        connection_response(l, out, id, 0, scid, L2CAP_CONNECT_NO_PSM, 0);
        return;
    }
    if (scid < L2CAP_CID_DYNAMIC) {
        connection_response(l, out, id, 0, scid, L2CAP_CONNECT_BAD_SCID, 0);
        return;
    }
    if (by_remote(l, scid) != 0) {
        connection_response(l, out, id, 0, scid, L2CAP_CONNECT_SCID_TAKEN, 0);
        return;
    }

    c = claim(l);
    if (c == 0) {
        connection_response(l, out, id, 0, scid, L2CAP_CONNECT_NO_ROOM, 0);
        return;
    }

    c->psm = psm;
    c->remote = scid;

    if (!l->secure) {
        /* Pending, authentication pending (4.3): answered for good by
         * `l2cap_secured`, with the same identifier. */
        c->state = L2CAP_WAIT_SECURE;
        c->ident = id;
        connection_response(l, out, id, c->local, scid,
                            L2CAP_CONNECT_PENDING, 0x0001);
        note(l, out, L2CAP_NOTE_SECURITY, c, 0);
        return;
    }

    connection_response(l, out, id, c->local, scid, L2CAP_CONNECT_OK, 0);
    configure(l, c, out);
}

void l2cap_secured(struct l2cap_link *l, struct l2cap_out *out)
{
    unsigned i;

    l->secure = true;

    for (i = 0; i < L2CAP_CHANNELS; i++) {
        struct l2cap_channel *c = &l->ch[i];

        if (c->state == L2CAP_WAIT_SECURE) {
            connection_response(l, out, c->ident, c->local, c->remote,
                                L2CAP_CONNECT_OK, 0);
            configure(l, c, out);
        }
    }
}

/* The answer to ours (4.3): connected, still pending, or refused. */
static void connection_answered(struct l2cap_link *l, struct l2cap_out *out,
                                uint8_t id, const uint8_t *d)
{
    uint16_t dcid = get_le16(d), scid = get_le16(d + 2);
    uint16_t result = get_le16(d + 4);
    struct l2cap_channel *c = by_local(l, scid);

    if (c == 0 || c->state != L2CAP_WAIT_CONNECT || c->ident != id) {
        l->refused++;
        return;
    }

    if (result == L2CAP_CONNECT_PENDING) {
        return;
    }

    if (result != L2CAP_CONNECT_OK || dcid < L2CAP_CID_DYNAMIC) {
        close_channel(l, c, out, result != L2CAP_CONNECT_OK ? result : 0xFFFFu);
        return;
    }

    c->remote = dcid;
    configure(l, c, out);
}

/*
 * Their configuration (4.4, 5): every option read, and answered with what
 * we take. An MTU below BR/EDR's least is answered with the least; a mode
 * other than Basic with Basic; an option we do not know, and that is not
 * a hint, by its type.
 */
static void configure_request(struct l2cap_link *l, struct l2cap_out *out,
                              uint8_t id, const uint8_t *d, unsigned length)
{
    uint16_t dcid = get_le16(d), flags = get_le16(d + 2);
    struct l2cap_channel *c = by_local(l, dcid);
    uint8_t answer[L2CAP_OUT_FRAME - L2CAP_HEADER - 4u];
    uint8_t unknown[16];
    unsigned at = 4, unknowns = 0, n;
    uint16_t result = L2CAP_CONFIG_OK, mtu = L2CAP_MTU;
    bool mtu_low = false, rfc_other = false;

    if (c == 0 || (c->state != L2CAP_CONFIG && c->state != L2CAP_OPEN)) {
        reject(l, out, id, L2CAP_REJECT_BAD_CID, dcid, 0);
        return;
    }

    while (at < length) {
        uint8_t type, olen;

        if (length - at < 2u || length - at - 2u < d[at + 1]) {
            result = L2CAP_CONFIG_REJECTED;
            break;
        }
        type = d[at];
        olen = d[at + 1];

        if ((type & ~OPTION_HINT) == OPTION_MTU && olen == 2u) {
            mtu = get_le16(d + at + 2);
            mtu_low = mtu < L2CAP_MTU_LEAST;
        } else if ((type & ~OPTION_HINT) == OPTION_RFC && olen == 9u) {
            rfc_other = d[at + 2] != 0;     /* 0 is Basic mode */
        } else if ((type & ~OPTION_HINT) == OPTION_FLUSH && olen == 2u) {
            /* Taken: we never flush. */
        } else if ((type & ~OPTION_HINT) == OPTION_QOS && olen == 22u) {
            /* Taken: best effort is all a keyboard needs. */
        } else if ((type & OPTION_HINT) == 0) {
            if (unknowns < sizeof unknown) {
                unknown[unknowns++] = type;
            }
        }
        at += 2u + olen;
    }

    put_le16(answer, c->remote);
    put_le16(answer + 2, (uint16_t)(flags & 1u));
    n = 6;

    if (result == L2CAP_CONFIG_OK && unknowns != 0) {
        result = L2CAP_CONFIG_UNKNOWN;
        memcpy(answer + n, unknown, unknowns);
        n += unknowns;
    } else if (result == L2CAP_CONFIG_OK && (mtu_low || rfc_other)) {
        result = L2CAP_CONFIG_UNACCEPTABLE;
        if (mtu_low) {
            answer[n++] = OPTION_MTU;
            answer[n++] = 2;
            put_le16(answer + n, L2CAP_MTU_LEAST);
            n += 2;
        }
        if (rfc_other) {
            answer[n++] = OPTION_RFC;
            answer[n++] = 9;
            memset(answer + n, 0, 9);
            n += 9;
        }
    }
    put_le16(answer + 4, result);

    (void)command(l, out, L2CAP_CONFIGURE_RESPONSE, id, answer, n);

    /* Taken, and no more to come: theirs is done. */
    if (result == L2CAP_CONFIG_OK && (flags & 1u) == 0) {
        c->remote_mtu = mtu;
        c->theirs_done = true;
        opened_if_done(l, c, out);
    }
}

/* Their answer to our configuration (4.5). */
static void configure_answered(struct l2cap_link *l, struct l2cap_out *out,
                               uint8_t id, const uint8_t *d)
{
    uint16_t scid = get_le16(d), flags = get_le16(d + 2);
    uint16_t result = get_le16(d + 4);
    struct l2cap_channel *c = by_local(l, scid);

    if (c == 0 || c->state != L2CAP_CONFIG || c->ident != id) {
        l->refused++;
        return;
    }

    if (result == L2CAP_CONFIG_PENDING || (flags & 1u) != 0) {
        return;
    }

    if (result != L2CAP_CONFIG_OK) {
        l2cap_disconnect(l, c->local, out);
        return;
    }

    c->ours_done = true;
    opened_if_done(l, c, out);
}

void l2cap_disconnect(struct l2cap_link *l, uint16_t cid,
                      struct l2cap_out *out)
{
    struct l2cap_channel *c = by_local(l, cid);
    uint8_t d[4];

    if (c == 0 || c->state == L2CAP_WAIT_DISCONNECT) {
        return;
    }

    /* Nothing to say to a device that never heard of the channel. */
    if (c->state == L2CAP_WAIT_CONNECT) {
        close_channel(l, c, out, 0);
        return;
    }

    put_le16(d, c->remote);
    put_le16(d + 2, c->local);
    c->state = L2CAP_WAIT_DISCONNECT;
    c->ident = ident(l);
    (void)command(l, out, L2CAP_DISCONNECT_REQUEST, c->ident, d, sizeof d);
}

static void disconnect_request(struct l2cap_link *l, struct l2cap_out *out,
                               uint8_t id, const uint8_t *d)
{
    uint16_t dcid = get_le16(d), scid = get_le16(d + 2);
    struct l2cap_channel *c = by_local(l, dcid);

    if (c == 0 || c->remote != scid) {
        reject(l, out, id, L2CAP_REJECT_BAD_CID, dcid, scid);
        return;
    }

    (void)command(l, out, L2CAP_DISCONNECT_RESPONSE, id, d, 4);
    close_channel(l, c, out, 0);
}

static void disconnect_answered(struct l2cap_link *l, struct l2cap_out *out,
                                uint8_t id, const uint8_t *d)
{
    struct l2cap_channel *c = by_local(l, get_le16(d + 2));

    if (c == 0 || c->state != L2CAP_WAIT_DISCONNECT || c->ident != id) {
        l->refused++;
        return;
    }

    close_channel(l, c, out, 0);
}

/* A Command Reject of one of ours: the channel it was about is closed. */
static void rejected(struct l2cap_link *l, struct l2cap_out *out, uint8_t id)
{
    unsigned i;

    for (i = 0; i < L2CAP_CHANNELS; i++) {
        struct l2cap_channel *c = &l->ch[i];

        if (c->ident == id && (c->state == L2CAP_WAIT_CONNECT
                               || (c->state == L2CAP_CONFIG && !c->ours_done)
                               || c->state == L2CAP_WAIT_DISCONNECT)) {
            close_channel(l, c, out, 0xFFFFu);
            return;
        }
    }
}

static void information_request(struct l2cap_link *l, struct l2cap_out *out,
                                uint8_t id, uint16_t type)
{
    uint8_t d[8];

    put_le16(d, type);

    if (type == INFO_EXTENDED_FEATURES) {
        put_le16(d + 2, 0);                 /* success */
        put_le32(d + 4, 0);                 /* none of them */
        (void)command(l, out, L2CAP_INFO_RESPONSE, id, d, 8);
    } else {
        put_le16(d + 2, 1);                 /* not supported */
        (void)command(l, out, L2CAP_INFO_RESPONSE, id, d, 4);
    }
}

/* One command off the signalling channel; false when it is shorter than
 * its code needs, which ends the frame's reading. */
static bool one_command(struct l2cap_link *l, struct l2cap_out *out, uint8_t code,
                   uint8_t id, const uint8_t *d, unsigned length)
{
    static const uint8_t need[12] = {
        0, 2, 4, 8, 4, 6, 4, 4, 0, 0, 2, 4,
    };

    if (code < sizeof need && length < need[code]) {
        return false;
    }

    switch (code) {
    case L2CAP_COMMAND_REJECT:
        rejected(l, out, id);
        break;
    case L2CAP_CONNECTION_REQUEST:
        connection_request(l, out, id, d);
        break;
    case L2CAP_CONNECTION_RESPONSE:
        connection_answered(l, out, id, d);
        break;
    case L2CAP_CONFIGURE_REQUEST:
        configure_request(l, out, id, d, length);
        break;
    case L2CAP_CONFIGURE_RESPONSE:
        configure_answered(l, out, id, d);
        break;
    case L2CAP_DISCONNECT_REQUEST:
        disconnect_request(l, out, id, d);
        break;
    case L2CAP_DISCONNECT_RESPONSE:
        disconnect_answered(l, out, id, d);
        break;
    case L2CAP_ECHO_REQUEST:
        /* Its data back when a frame of ours holds it, none when not:
         * the data of an echo is optional (4.8). */
        (void)command(l, out, L2CAP_ECHO_RESPONSE, id, d,
                      length <= L2CAP_OUT_FRAME - L2CAP_HEADER - 4u
                      ? length : 0u);
        break;
    case L2CAP_ECHO_RESPONSE:
    case L2CAP_INFO_RESPONSE:
        break;                              /* we never ask */
    case L2CAP_INFO_REQUEST:
        information_request(l, out, id, get_le16(d));
        break;
    default:
        reject(l, out, id, L2CAP_REJECT_NOT_UNDERSTOOD, 0, 0);
        break;
    }

    return true;
}

void l2cap_input(struct l2cap_link *l, const uint8_t *f, unsigned length,
                 struct l2cap_out *out)
{
    uint16_t cid;
    unsigned payload, at;

    if (length < L2CAP_HEADER || length != L2CAP_HEADER + get_le16(f)) {
        l->refused++;
        return;
    }

    payload = length - L2CAP_HEADER;
    cid = get_le16(f + 2);
    f += L2CAP_HEADER;

    if (cid == L2CAP_CID_SIGNALLING) {
        /* Several commands to a frame on BR/EDR (4): each a code, an
         * identifier, a length and that many bytes. */
        for (at = 0; at < payload;) {
            unsigned clen;

            if (payload - at < 4u
                || payload - at - 4u < (clen = get_le16(f + at + 2))) {
                l->refused++;
                return;
            }

            /* Identifier 0 is never valid: the command is not read. */
            if (f[at + 1] == 0
                || !one_command(l, out, f[at], f[at + 1], f + at + 4, clen)) {
                l->refused++;
                return;
            }
            at += 4u + clen;
        }
        return;
    }

    if (cid >= L2CAP_CID_DYNAMIC) {
        struct l2cap_channel *c = by_local(l, cid);

        if (c == 0 || c->state != L2CAP_OPEN || payload > L2CAP_MTU) {
            l->refused++;
            return;
        }

        if (out->notes == L2CAP_OUT_NOTES) {
            l->dropped++;
            return;
        }
        note(l, out, L2CAP_NOTE_DATA, c, 0);
        out->note[out->notes - 1u].data = f;
        out->note[out->notes - 1u].length = payload;
        return;
    }

    /* The connectionless channel and the rest of the fixed ones: nothing
     * here listens on them. */
    l->refused++;
}

bool l2cap_send(struct l2cap_link *l, uint16_t cid, const uint8_t *data,
                unsigned length, struct l2cap_out *out)
{
    struct l2cap_channel *c = by_local(l, cid);

    if (c == 0 || c->state != L2CAP_OPEN || length > c->remote_mtu) {
        return false;
    }

    return frame(l, out, c->remote, data, length);
}
