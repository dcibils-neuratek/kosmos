/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Low Energy keyboards and mice. `le.h` says what; the section numbers are
 * the Core specification's, Volume 4 Part E unless they say otherwise.
 */

#include "le.h"

#include <string.h>

#include "gap_decode.h"
#include "../../include/bytes.h"

/* What a connection asks for (7.8.12): scanning all the time, 96 slots of
 * 0.625 ms; a connection event every 7.5 to 15 ms, which a pointer wants;
 * no latency; and a link given up after two seconds of silence. */
#define SCAN_INTERVAL       0x0060u
#define SCAN_WINDOW         0x0060u
#define INTERVAL_MIN        0x0006u     /* 1.25 ms units */
#define INTERVAL_MAX        0x000Cu
#define SUPERVISION         0x00C8u     /* 10 ms units */

#define POLICY_ADDRESS      0x00u       /* the peer address given */
#define POLICY_ACCEPT_LIST  0x01u       /* whoever is on the list */

#define REASON_AUTH_FAILURE 0x05u
#define REASON_USER_ENDED   0x13u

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

static void news(struct classic_out *out, uint32_t what, const uint8_t address[6])
{
    out->news |= what;
    memcpy(out->address, address, 6);
}

static struct le_link *by_handle(struct le *l, uint16_t handle)
{
    unsigned i;

    for (i = 0; i < LE_LINKS; i++) {
        if (l->link[i].up && l->link[i].handle == handle) {
            return &l->link[i];
        }
    }
    return 0;
}

static struct le_link *by_address(struct le *l, const uint8_t address[6])
{
    unsigned i;

    for (i = 0; i < LE_LINKS; i++) {
        if (l->link[i].up && memcmp(l->link[i].address, address, 6) == 0) {
            return &l->link[i];
        }
    }
    return 0;
}

const struct le_link *le_link_to(const struct le *l, const uint8_t address[6])
{
    return by_address((struct le *)l, address);
}

static struct le_key *key_for(struct le *l, const uint8_t address[6])
{
    unsigned i;

    for (i = 0; i < LE_KEYS_KEPT; i++) {
        if (l->keys[i].used && memcmp(l->keys[i].address, address, 6) == 0) {
            return &l->keys[i];
        }
    }
    return 0;
}

const struct le_key *le_key_for(const struct le *l, const uint8_t address[6])
{
    return key_for((struct le *)l, address);
}

static bool pairing(const struct le *l)
{
    return l->pair.state != CLASSIC_PAIR_NONE
        && l->pair.state != CLASSIC_PAIR_DONE
        && l->pair.state != CLASSIC_PAIR_FAILED;
}

static void failed(struct le *l, uint8_t why, uint8_t status,
                   struct classic_out *out)
{
    if (!pairing(l)) {
        return;
    }
    l->pair.state = CLASSIC_PAIR_FAILED;
    l->pair.why = why;
    l->pair.status = status;
    news(out, CLASSIC_NEWS_FAILED, l->pair.address);
}

static void disconnect(struct le_link *k, uint8_t reason, struct classic_out *out)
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

/* Our address and the device's as f5 and f6 take them: the type first,
 * then most significant first. */
static void address7(uint8_t out[7], uint8_t random, const uint8_t address[6])
{
    unsigned i;

    out[0] = random;
    for (i = 0; i < 6; i++) {
        out[1 + i] = address[5 - i];
    }
}

/*------------------------------------------------------------ connecting */

static void create(struct le *l, uint8_t policy, uint8_t random,
                   const uint8_t address[6], struct classic_out *out)
{
    uint8_t p[25];

    put_le16(p, SCAN_INTERVAL);
    put_le16(p + 2, SCAN_WINDOW);
    p[4] = policy;
    p[5] = random;
    memcpy(p + 6, address, 6);
    p[12] = 0x00;                           /* our public address */
    put_le16(p + 13, INTERVAL_MIN);
    put_le16(p + 15, INTERVAL_MAX);
    put_le16(p + 17, 0);                    /* latency */
    put_le16(p + 19, SUPERVISION);
    put_le16(p + 21, 0);                    /* connection event lengths */
    put_le16(p + 23, 0);
    command(out, HCI_LE_CREATE_CONNECTION, p, sizeof p);
    l->connecting = policy == POLICY_ADDRESS ? LE_DIRECT : LE_BACKGROUND;
}

/* What to connect to next, when nothing is being connected: the device
 * being paired, or every kept one not connected, through the list. */
static void connect_next(struct le *l, struct classic_out *out)
{
    uint8_t p[7];
    unsigned i, listed = 0;

    if (!l->started || l->quiet || l->connecting != LE_IDLE) {
        return;
    }
    if (l->pair.state == CLASSIC_PAIR_CONNECTING) {
        if (by_address(l, l->pair.address) == 0) {
            create(l, POLICY_ADDRESS, l->pair_random, l->pair.address, out);
        }
        return;
    }

    for (i = 0; i < LE_KEYS_KEPT; i++) {
        const struct le_key *k = &l->keys[i];

        if (!k->used || by_address(l, k->address) != 0) {
            continue;
        }
        if (listed++ == 0) {
            command(out, HCI_LE_CLEAR_ACCEPT_LIST, 0, 0);
        }
        p[0] = (k->type & LE_KEY_RANDOM) != 0;
        memcpy(p + 1, k->address, 6);
        command(out, HCI_LE_ADD_ACCEPT_LIST, p, 7);
    }
    if (listed > 0) {
        static const uint8_t anyone[6];

        create(l, POLICY_ACCEPT_LIST, 0, anyone, out);
    }
}

/* The list of kept devices changed: a waiting connection cancelled, to be
 * made again with the new list, or one made now. */
static void refresh(struct le *l, struct classic_out *out)
{
    if (l->connecting == LE_BACKGROUND) {
        command(out, HCI_LE_CREATE_CANCEL, 0, 0);
        l->connecting = LE_CANCELLING;
    } else {
        connect_next(l, out);
    }
}

/*------------------------------------------------------------------ start */

void le_start(struct le *l, const uint8_t own[6], uint16_t length,
              uint16_t packets, struct classic *shared, const uint8_t seed[32])
{
    struct le_key keys[LE_KEYS_KEPT];
    unsigned age = l->key_age;
    bool quiet = l->quiet;

    memcpy(keys, l->keys, sizeof keys);
    memset(l, 0, sizeof *l);
    memcpy(l->keys, keys, sizeof keys);
    l->key_age = age;
    l->quiet = quiet;
    memcpy(l->own, own, 6);
    drbg_seed(&l->rng, seed);

    if (packets != 0 && length != 0) {
        l->acl_length = length;
        l->acl_packets = packets;
        l->own_free = packets;
        l->free = &l->own_free;
    } else {
        l->acl_length = shared->acl_length;
        l->acl_packets = shared->acl_packets;
        l->free = &shared->acl_free;
    }
    l->started = true;
}

void le_reset(struct le *l)
{
    struct le_key keys[LE_KEYS_KEPT];
    unsigned age = l->key_age;
    bool quiet = l->quiet;

    memcpy(keys, l->keys, sizeof keys);
    memset(l, 0, sizeof *l);
    memcpy(l->keys, keys, sizeof keys);
    l->key_age = age;
    l->quiet = quiet;
}

void le_setup(struct le *l, struct classic_out *out)
{
    l->quiet = false;
    connect_next(l, out);
}

void le_quiet(struct le *l, struct classic_out *out)
{
    unsigned i;

    l->quiet = true;
    if (l->connecting == LE_DIRECT || l->connecting == LE_BACKGROUND) {
        command(out, HCI_LE_CREATE_CANCEL, 0, 0);
        l->connecting = LE_CANCELLING;
    }
    for (i = 0; i < LE_LINKS; i++) {
        if (l->link[i].up) {
            disconnect(&l->link[i], REASON_USER_ENDED, out);
        }
    }
}

/*------------------------------------------------------------------- keys */

static void keep_key(struct le *l, const uint8_t address[6],
                     const uint8_t ltk[LE_LTK], uint8_t type)
{
    struct le_key *k = key_for(l, address);
    unsigned i;

    for (i = 0; k == 0 && i < LE_KEYS_KEPT; i++) {
        if (!l->keys[i].used) {
            k = &l->keys[i];
        }
    }
    for (i = 0; k == 0 && i < LE_KEYS_KEPT; i++) {
        if (i == 0 || l->keys[i].age < k->age) {
            k = &l->keys[i];
        }
    }
    k->used = true;
    memcpy(k->address, address, 6);
    memcpy(k->ltk, ltk, LE_LTK);
    k->type = type;
    k->age = ++l->key_age;
}

bool le_key_add(struct le *l, const uint8_t address[6],
                const uint8_t ltk[LE_LTK], uint8_t type, struct classic_out *out)
{
    unsigned i;

    if ((type & ~(LE_KEY_RANDOM | LE_KEY_AUTHENTICATED)) != LE_KEY_MARK) {
        return false;
    }
    if (key_for(l, address) == 0) {
        for (i = 0; i < LE_KEYS_KEPT && l->keys[i].used; i++) {
        }
        if (i == LE_KEYS_KEPT) {
            return false;
        }
    }
    keep_key(l, address, ltk, type);
    refresh(l, out);
    return true;
}

bool le_forget(struct le *l, const uint8_t address[6], struct classic_out *out)
{
    struct le_key *key = key_for(l, address);
    struct le_link *k = by_address(l, address);

    if (key != 0) {
        memset(key, 0, sizeof *key);
        refresh(l, out);
    }
    if (k != 0) {
        disconnect(k, REASON_USER_ENDED, out);
    }
    return key != 0 || k != 0;
}

bool le_disconnect(struct le *l, const uint8_t address[6],
                   struct classic_out *out)
{
    struct le_link *k = by_address(l, address);

    if (k == 0) {
        return false;
    }
    disconnect(k, REASON_USER_ENDED, out);
    return true;
}

/*----------------------------------------------------------------- pairing */

static void send_frame(struct le *l, struct le_link *k, uint16_t cid,
                       const uint8_t *data, unsigned length)
{
    struct le_frame *f;

    if (l->tx_count == LE_TX || 4u + length > sizeof f->bytes) {
        l->tx_dropped++;
        return;
    }
    f = &l->tx[(l->tx_head + l->tx_count) % LE_TX];
    f->handle = k->handle;
    f->length = (uint16_t)(4u + length);
    f->sent = 0;
    put_le16(f->bytes, (uint16_t)length);
    put_le16(f->bytes + 2, cid);
    memcpy(f->bytes + 4, data, length);
    l->tx_count++;
}

static void smp_begin_on(struct le *l, struct le_link *k)
{
    uint8_t a[7], b[7], pdu[SMP_PDU_MAX];
    unsigned n;

    address7(a, 0, l->own);
    address7(b, k->random, k->address);
    n = smp_begin(&k->smp, &l->rng, a, b, pdu);
    send_frame(l, k, SMP_CID, pdu, n);
    l->pair.state = CLASSIC_PAIR_AUTHENTICATING;
}

bool le_pair(struct le *l, const uint8_t address[6], uint8_t random,
             struct classic_out *out)
{
    struct le_link *k;
    struct le_key *key;
    unsigned i, used = 0;

    if (pairing(l)) {
        return false;
    }
    memset(&l->pair, 0, sizeof l->pair);
    memcpy(l->pair.address, address, 6);
    l->pair_random = random;
    l->pair.state = CLASSIC_PAIR_CONNECTING;
    l->give_up = false;

    key = key_for(l, address);
    if (key != 0) {
        memset(key, 0, sizeof *key);
    }

    k = by_address(l, address);
    if (k != 0) {
        k->pairing = true;
        smp_begin_on(l, k);
        return true;
    }

    for (i = 0; i < LE_LINKS; i++) {
        used += l->link[i].up ? 1u : 0u;
    }
    if (used == LE_LINKS) {
        failed(l, CLASSIC_WHY_NO_ROOM, 0, out);
        return true;
    }

    refresh(l, out);
    return true;
}

void le_give_up(struct le *l, struct classic_out *out)
{
    if (l->pair.state != CLASSIC_PAIR_CONNECTING || l->give_up) {
        return;
    }
    if (l->connecting == LE_DIRECT) {
        command(out, HCI_LE_CREATE_CANCEL, 0, 0);
        l->connecting = LE_CANCELLING;
        l->give_up = true;
        return;
    }
    failed(l, CLASSIC_WHY_NO_ANSWER, 0, out);
}

/* What SMP said: shown, kept, encrypted, or failed. */
static void smp_said(struct le *l, struct le_link *k, unsigned said,
                     struct classic_out *out)
{
    if (said & SMP_SAID_PASSKEY) {
        l->pair.state = CLASSIC_PAIR_PASSKEY;
        l->pair.passkey = k->smp.passkey;
        news(out, CLASSIC_NEWS_PASSKEY, k->address);
    }
    if (said & SMP_SAID_KEYPRESS) {
        l->pair.typed = k->smp.typed;
        news(out, CLASSIC_NEWS_KEYPRESS, k->address);
    }
    if (said & SMP_SAID_FAILED) {
        uint8_t r = k->smp.reason;

        failed(l, r == SMP_FAIL_PASSKEY || r == SMP_FAIL_CONFIRM
                  ? CLASSIC_WHY_PASSKEY : CLASSIC_WHY_AUTHENTICATION, r, out);
        disconnect(k, REASON_AUTH_FAILURE, out);
    }
    if (said & SMP_SAID_DONE) {
        uint8_t ltk[LE_LTK], type, p[28];
        unsigned i;

        for (i = 0; i < LE_LTK; i++) {
            ltk[i] = k->smp.ltk[LE_LTK - 1u - i];
        }
        type = (uint8_t)(LE_KEY_MARK | (k->random ? LE_KEY_RANDOM : 0u)
                         | (k->smp.passkey_entry ? LE_KEY_AUTHENTICATED : 0u));
        keep_key(l, k->address, ltk, type);
        out->key_type = type;
        news(out, CLASSIC_NEWS_PAIRED, k->address);
        l->pair.state = CLASSIC_PAIR_ENCRYPTING;

        /* A key made by SC pairing has no Rand and no EDIV (7.8.24). */
        put_le16(p, k->handle);
        memset(p + 2, 0, 10);
        memcpy(p + 12, ltk, LE_LTK);
        command(out, HCI_LE_ENABLE_ENCRYPTION, p, sizeof p);
        memset(ltk, 0, sizeof ltk);
        memset(p, 0, sizeof p);
    }
}

/*----------------------------------------------------------------- events */

static void connection_complete(struct le *l, const uint8_t *p, unsigned n,
                                struct classic_out *out)
{
    uint8_t was = l->connecting;
    struct le_link *k = 0;
    const struct le_key *key;
    unsigned i;

    if (n < 19u) {
        l->events_refused++;
        return;
    }
    l->connecting = LE_IDLE;

    if (p[1] != 0) {
        if (was == LE_DIRECT || (was == LE_CANCELLING && l->give_up)) {
            failed(l, p[1] == HCI_ERROR_UNKNOWN_CONNECTION
                      ? CLASSIC_WHY_NO_ANSWER : CLASSIC_WHY_REFUSED, p[1], out);
        }
        l->give_up = false;
        connect_next(l, out);
        return;
    }

    for (i = 0; i < LE_LINKS && k == 0; i++) {
        if (!l->link[i].up) {
            k = &l->link[i];
        }
    }
    if (k == 0) {
        uint8_t d[3];

        put_le16(d, get_le16(p + 2) & 0x0FFFu);
        d[2] = HCI_ERROR_NO_RESOURCES;
        command(out, HCI_DISCONNECT, d, 3);
        return;
    }

    memset(k, 0, sizeof *k);
    k->up = true;
    k->handle = get_le16(p + 2) & 0x0FFFu;
    k->random = p[5] & 1u;
    memcpy(k->address, p + 6, 6);
    bthid_start(&k->hid);
    news(out, CLASSIC_NEWS_CONNECTED, k->address);

    key = key_for(l, k->address);
    if (l->pair.state == CLASSIC_PAIR_CONNECTING
        && memcmp(l->pair.address, k->address, 6) == 0) {
        k->pairing = true;
        smp_begin_on(l, k);
    } else if (key != 0) {
        uint8_t e[28];

        put_le16(e, k->handle);
        memset(e + 2, 0, 10);
        memcpy(e + 12, key->ltk, LE_LTK);
        command(out, HCI_LE_ENABLE_ENCRYPTION, e, sizeof e);
        memset(e, 0, sizeof e);
    } else {
        disconnect(k, REASON_USER_ENDED, out);
        news(out, CLASSIC_NEWS_REJECTED, k->address);
    }
    l->give_up = false;
    connect_next(l, out);
}

static void drop_frames(struct le *l, uint16_t handle)
{
    struct le_frame keep[LE_TX];
    unsigned i, n = 0;

    for (i = 0; i < l->tx_count; i++) {
        const struct le_frame *f = &l->tx[(l->tx_head + i) % LE_TX];

        if (f->handle != handle) {
            keep[n++] = *f;
        }
    }
    l->tx_head = 0;
    l->tx_count = n;
    memcpy(l->tx, keep, n * sizeof keep[0]);
}

static void give_back(struct le *l, unsigned done)
{
    *l->free = (uint16_t)(*l->free + done > l->acl_packets
                          ? l->acl_packets : *l->free + done);
}

static void disconnected(struct le *l, struct le_link *k, uint8_t reason,
                         struct classic_out *out)
{
    struct bthid_input in;

    memset(&in, 0, sizeof in);
    bthid_release(&k->hid, &in);
    classic_input(out, &in);

    give_back(l, k->in_flight);
    drop_frames(l, k->handle);
    if (k->pairing) {
        failed(l, CLASSIC_WHY_GONE, reason, out);
    }
    out->status = reason;
    news(out, CLASSIC_NEWS_DISCONNECTED, k->address);
    memset(k, 0, sizeof *k);
    refresh(l, out);
}

static void encryption(struct le *l, struct le_link *k, const uint8_t *p,
                       struct classic_out *out)
{
    uint8_t att[ATT_MTU];
    unsigned n;

    if (p[0] != 0 || p[3] == 0) {
        if (k->pairing) {
            failed(l, CLASSIC_WHY_ENCRYPTION, p[0], out);
        }
        disconnect(k, REASON_AUTH_FAILURE, out);
        return;
    }
    k->encrypted = true;
    news(out, CLASSIC_NEWS_ENCRYPTED, k->address);
    if (k->pairing) {
        l->pair.state = CLASSIC_PAIR_CHANNELS;
    }
    n = hogp_start(&k->hogp, att);
    send_frame(l, k, ATT_CID, att, n);
}

static void completed(struct le *l, const struct hci_event *e)
{
    unsigned count = e->params[0], i;

    if (e->length != 1u + 4u * count) {
        return;
    }
    for (i = 0; i < count; i++) {
        struct le_link *k = by_handle(l, get_le16(e->params + 1 + 4 * i) & 0x0FFFu);
        unsigned done = get_le16(e->params + 3 + 4 * i);

        if (k == 0) {
            continue;
        }
        if (done > k->in_flight) {
            done = k->in_flight;
        }
        k->in_flight -= done;
        give_back(l, done);
    }
}

bool le_event(struct le *l, const struct hci_event *e, struct classic_out *out)
{
    struct le_link *k;

    if (!l->started || e->length == 0) {
        return false;
    }

    switch (e->code) {
    case HCI_EVENT_LE_META:
        if (e->params[0] != HCI_LE_CONNECTION_COMPLETE) {
            return false;
        }
        connection_complete(l, e->params, e->length, out);
        return true;

    case HCI_EVENT_DISCONNECTED:
        if (e->length < 4u || e->params[0] != 0
            || (k = by_handle(l, get_le16(e->params + 1) & 0x0FFFu)) == 0) {
            return false;
        }
        disconnected(l, k, e->params[3], out);
        return true;

    case HCI_EVENT_ENCRYPTION_CHANGE:
        if (e->length < 4u
            || (k = by_handle(l, get_le16(e->params + 1) & 0x0FFFu)) == 0) {
            return false;
        }
        encryption(l, k, e->params, out);
        return true;

    case HCI_EVENT_COMPLETED_PACKETS:
        completed(l, e);
        return false;

    default:
        return false;
    }
}

bool le_answered(struct le *l, const struct hci_answer *a,
                 struct classic_out *out)
{
    switch (a->opcode) {
    case HCI_LE_CREATE_CONNECTION:
        /* Refused at once: no connection is waiting. */
        if (a->status != 0) {
            if (l->connecting == LE_DIRECT) {
                failed(l, CLASSIC_WHY_REFUSED, a->status, out);
            }
            l->connecting = LE_IDLE;
        }
        return true;

    case HCI_LE_CREATE_CANCEL:
        /* Nothing to cancel: the connection came first and has been read. */
        if (a->status != 0 && l->connecting == LE_CANCELLING) {
            l->connecting = LE_IDLE;
            connect_next(l, out);
        }
        return true;

    case HCI_LE_ENABLE_ENCRYPTION:
        if (a->status != 0) {
            failed(l, CLASSIC_WHY_ENCRYPTION, a->status, out);
        }
        return true;

    case HCI_LE_CLEAR_ACCEPT_LIST:
    case HCI_LE_ADD_ACCEPT_LIST:
        return true;

    default:
        return false;
    }
}

/*------------------------------------------------------------------- ACL */

static void att(struct le *l, struct le_link *k, const uint8_t *p, unsigned n,
                struct classic_out *out)
{
    uint8_t reply[ATT_MTU];
    unsigned m = 0;

    if (n == 0) {
        return;
    }
    if (p[0] == ATT_NOTIFICATION) {
        uint8_t report[ATT_MTU];
        unsigned r = hogp_input(&k->hogp, p, n, report);

        if (r != 0) {
            struct bthid_input in;

            memset(&in, 0, sizeof in);
            bthid_report(&k->hid, report, r, &in);
            classic_input(out, &in);
        }
        return;
    }
    if ((p[0] & 1u) == 0 || p[0] == ATT_INDICATION || !k->encrypted
        || k->hogp.phase >= HOGP_ON) {
        m = att_refuse(p, n, reply);
        if (m != 0) {
            send_frame(l, k, ATT_CID, reply, m);
        }
        return;
    }

    switch (hogp_take(&k->hogp, p, n, reply, &m)) {
    case HOGP_MAPPED:
        bthid_layout_read(&k->hid.layout, k->hogp.map, k->hogp.map_length);
        k->hid.described = true;
        m = k->hid.layout.report ? hogp_notify(&k->hogp, reply) : 0;
        if (m == 0) {
            failed(l, CLASSIC_WHY_HID, 0, out);
            disconnect(k, REASON_USER_ENDED, out);
        }
        break;

    case HOGP_READY:
        k->hid_up = true;
        k->hid.on = true;
        if (k->pairing) {
            l->pair.state = CLASSIC_PAIR_DONE;
            k->pairing = false;
        }
        news(out, CLASSIC_NEWS_KEYBOARD, k->address);
        break;

    case HOGP_GAVE_UP:
        failed(l, k->hogp.error == 0 ? CLASSIC_WHY_HID : CLASSIC_WHY_CHANNELS,
               k->hogp.error, out);
        disconnect(k, REASON_USER_ENDED, out);
        break;

    default:
        break;
    }
    if (m != 0) {
        send_frame(l, k, ATT_CID, reply, m);
    }
}

static void smp_in(struct le *l, struct le_link *k, const uint8_t *p,
                   unsigned n, struct classic_out *out)
{
    uint8_t reply[SMP_PDU_MAX];
    unsigned said, m;

    /* A kept device's link is encrypted as it connects, and nothing pairs
     * unasked: SMP from a link not being paired is not answered. */
    if (!k->pairing) {
        return;
    }
    m = smp_take(&k->smp, &l->rng, p, n, reply, &said);
    if (m != 0) {
        send_frame(l, k, SMP_CID, reply, m);
    }
    smp_said(l, k, said, out);
}

/* LE signalling: a parameter update refused, anything else not understood
 * (Volume 3 Part A 4.1, 4.20). */
static void signalling(struct le *l, struct le_link *k, const uint8_t *p,
                       unsigned n)
{
    uint8_t reply[6];

    if (n < 4u || p[0] == LE_SIGNAL_REJECT || p[0] == LE_SIGNAL_UPDATE_RESPONSE) {
        return;
    }
    reply[0] = p[0] == LE_SIGNAL_UPDATE_REQUEST ? LE_SIGNAL_UPDATE_RESPONSE
                                                : LE_SIGNAL_REJECT;
    reply[1] = p[1];
    put_le16(reply + 2, 2);
    put_le16(reply + 4, p[0] == LE_SIGNAL_UPDATE_REQUEST ? 0x0001u : 0x0000u);
    send_frame(l, k, LE_SIGNAL_CID, reply, 6);
}

bool le_acl(struct le *l, const uint8_t *packet, unsigned length,
            struct classic_out *out)
{
    struct hci_acl a;
    struct le_link *k;
    unsigned n;

    if (!hci_decode_acl(packet, length, &a)
        || (k = by_handle(l, a.handle)) == 0) {
        return false;
    }
    if (hci_acl_assemble(&k->rx, &a) != HCI_ACL_WHOLE) {
        return true;
    }

    n = get_le16(k->rx.bytes);
    if (4u + n != k->rx.have) {
        l->acl_refused++;
        return true;
    }
    switch (get_le16(k->rx.bytes + 2)) {
    case ATT_CID:
        att(l, k, k->rx.bytes + 4, n, out);
        break;
    case SMP_CID:
        smp_in(l, k, k->rx.bytes + 4, n, out);
        break;
    case LE_SIGNAL_CID:
        signalling(l, k, k->rx.bytes + 4, n);
        break;
    default:
        l->acl_refused++;
        break;
    }
    return true;
}

unsigned le_next_acl(struct le *l, uint8_t *out, unsigned room)
{
    struct le_frame *f;
    struct le_link *k;
    unsigned piece, n;

    if (l->tx_count == 0 || l->free == 0 || *l->free == 0 || l->acl_length == 0) {
        return 0;
    }
    f = &l->tx[l->tx_head];
    piece = f->length - f->sent;
    if (piece > l->acl_length) {
        piece = l->acl_length;
    }
    n = hci_acl_build(out, room, f->handle,
                      f->sent == 0 ? HCI_ACL_START_NO_FLUSH : HCI_ACL_CONTINUE,
                      f->bytes + f->sent, piece);
    if (n == 0) {
        return 0;
    }
    f->sent = (uint16_t)(f->sent + piece);
    (*l->free)--;
    k = by_handle(l, f->handle);
    if (k != 0) {
        k->in_flight++;
    }
    if (f->sent == f->length) {
        l->tx_head = (l->tx_head + 1u) % LE_TX;
        l->tx_count--;
    }
    return n;
}

uint32_t le_buttons(const struct le *l)
{
    uint32_t held = 0;
    unsigned i;

    for (i = 0; i < LE_LINKS; i++) {
        if (l->link[i].up) {
            held |= l->link[i].hid.buttons;
        }
    }
    return held;
}
