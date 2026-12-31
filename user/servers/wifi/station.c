/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The station's decisions. `station.h` says what and why; the section
 * numbers are IEEE Std 802.11-2020's - 11.1.4 for scanning, 11.3 for
 * authentication and association, 12.7.6 for the handshake.
 */

#include "station.h"

#include <string.h>

/* `user/include/bytes.h`, by its path from here: the host test compiles this
 * file with no include path for it. */
#include "../../include/bytes.h"

static const uint8_t BROADCAST[IEEE80211_ADDR] = {
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF
};

/* The listen interval an association request asks for, in beacons. */
#define LISTEN_INTERVAL 10u

void station_init(struct station *s, const struct station_config *c,
                  const struct wpa_crypto *crypto)
{
    memset(s, 0, sizeof *s);
    s->config = *c;
    s->crypto = crypto;

    if (s->config.rate_count > IEEE80211_RATES_MAX) {
        s->config.rate_count = IEEE80211_RATES_MAX;
    }
    if (s->config.channel_count > STATION_CHANNELS_MAX) {
        s->config.channel_count = STATION_CHANNELS_MAX;
    }
    if (s->config.tries == 0) {
        s->config.tries = 1;
    }
}

const char *station_reason_name(enum station_reason r)
{
    switch (r) {
    case STATION_REASON_NONE:              return "none";
    case STATION_REASON_USER:              return "disconnected";
    case STATION_REASON_NOT_FOUND:         return "network not found";
    case STATION_REASON_NEEDS_PASSWORD:    return "needs a password";
    case STATION_REASON_SECURITY_MISMATCH: return "network has no security";
    case STATION_REASON_UNSUPPORTED:       return "security not supported";
    case STATION_REASON_AUTH_REJECTED:     return "authentication refused";
    case STATION_REASON_AUTH_TIMEOUT:      return "no answer to authentication";
    case STATION_REASON_ASSOC_REJECTED:    return "association refused";
    case STATION_REASON_ASSOC_TIMEOUT:     return "no answer to association";
    case STATION_REASON_HANDSHAKE_TIMEOUT: return "no handshake";
    case STATION_REASON_WRONG_PASSWORD:    return "wrong password";
    case STATION_REASON_HANDSHAKE_FAILED:  return "handshake failed";
    case STATION_REASON_DEAUTHENTICATED:   return "the network ended it";
    case STATION_REASON_DISASSOCIATED:     return "disassociated";
    }
    return "?";
}

/*
 * The next action. A step is written to need at most four, so the table
 * never fills; if it ever did, the last one would be overwritten rather
 * than written past.
 */
static struct station_action *act(struct station_out *out,
                                  enum station_action_kind kind)
{
    struct station_action *a;

    if (out->count < STATION_ACTIONS_MAX) {
        out->count++;
    }
    a = &out->act[out->count - 1];
    memset(a, 0, sizeof *a);
    a->kind = kind;

    return a;
}

/* A frame slot, or 0 when both are taken - which no step does. */
static uint8_t *frame_slot(struct station_out *out, unsigned *slot)
{
    if (out->frames >= STATION_FRAMES_MAX) {
        return 0;
    }
    *slot = out->frames++;
    return out->frame[*slot];
}

static void sent(struct station_out *out, enum station_action_kind kind,
                 unsigned slot, unsigned length)
{
    if (length == 0) {
        out->frames--;
        return;
    }
    out->frame_length[slot] = length;
    act(out, kind)->slot = slot;
}

static uint16_t next_sequence(struct station *s)
{
    s->sequence = (uint16_t)((s->sequence + 1u) & 0x0FFFu);
    return s->sequence;
}

static void timer(struct station *s, struct station_out *out,
                  uint64_t deadline)
{
    /* 0 means no timer, so a deadline that lands on it is moved one on. */
    s->deadline = deadline == 0 ? 1 : deadline;
    act(out, STATION_ACT_TIMER)->deadline = s->deadline;
}

static void tune(struct station_out *out, uint8_t channel)
{
    act(out, STATION_ACT_TUNE)->channel = channel;
}

static void send_deauth(struct station *s, struct station_out *out,
                        uint16_t reason)
{
    unsigned slot;
    uint8_t *f = frame_slot(out, &slot);

    if (f != 0) {
        sent(out, STATION_ACT_SEND_MGMT, slot,
             ieee80211_build_deauth(f, STATION_FRAME_MAX, s->bss.bssid,
                                    s->config.addr, s->bss.bssid, reason,
                                    next_sequence(s)));
    }
}

/*
 * Back to idle, and why. `deauth` is the reason code to send the access
 * point when the station was authenticated with it, or 0 when there is
 * nothing to tell it: it sent us away, or never answered.
 */
static void leave(struct station *s, struct station_out *out,
                  enum station_reason reason, uint16_t code, uint16_t deauth)
{
    bool authenticated = s->state == STATION_ASSOCIATING
                      || s->state == STATION_HANDSHAKE
                      || s->state == STATION_CONNECTED;

    if (authenticated && deauth != 0) {
        send_deauth(s, out, deauth);
    }
    if (s->state == STATION_CONNECTED) {
        act(out, STATION_ACT_LINK_DOWN);
    }

    s->state = STATION_IDLE;
    s->reason = reason;
    s->code = code;
    s->deadline = 0;
    s->connecting = false;
    memset(&s->supplicant, 0, sizeof s->supplicant);

    if (reason != STATION_REASON_USER && reason != STATION_REASON_NONE) {
        act(out, STATION_ACT_FAILED);
    }
}

/* The station's rates for a channel, into `rates`, and how many: 11b's
 * four, 1, 2, 5.5 and 11 Mb/s, do not exist on 5 GHz. */
static unsigned rates_on(const struct station *s, unsigned channel,
                         uint8_t rates[IEEE80211_RATES_MAX])
{
    unsigned i, n = 0;

    for (i = 0; i < s->config.rate_count; i++) {
        uint8_t rate = s->config.rates[i] & 0x7Fu;
        bool cck = rate == 2u || rate == 4u || rate == 11u || rate == 22u;

        if (channel <= 14u || !cck) {
            rates[n++] = s->config.rates[i];
        }
    }

    return n;
}

/* Tune the next channel, ask who is there unless only listening, and
 * stay as long as `dwell` says. */
static void scan_channel(struct station *s, struct station_out *out,
                         uint64_t now)
{
    uint8_t channel = s->config.channels[s->scan_index];

    tune(out, channel);

    if (!s->config.passive) {
        uint8_t rates[IEEE80211_RATES_MAX];
        unsigned slot, rate_count = rates_on(s, channel, rates);
        uint8_t *f = frame_slot(out, &slot);

        /* A connection asks for its network by name, which is how a hidden
         * one answers; a scan asks everyone. */
        if (f != 0) {
            sent(out, STATION_ACT_SEND_MGMT, slot,
                 ieee80211_build_probe_req(
                     f, STATION_FRAME_MAX, s->config.addr, s->want_ssid,
                     s->connecting ? s->want_ssid_length : 0,
                     rates, rate_count, next_sequence(s)));
        }
    }

    timer(s, out, now + s->config.dwell);
}

static void join(struct station *s, struct station_out *out,
                 const struct ieee80211_bss *b, uint64_t now);

/* What the network the station can join looks like, for a secured
 * connection: CCMP between the two, a passphrase's AKM, a group cipher
 * the radios do, and protected management frames not required (that is
 * WPA3's, W5). */
static bool rsn_joinable(const struct ieee80211_bss *b)
{
    const struct ieee80211_rsn *r = &b->rsn;

    return r->present
        && ieee80211_rsn_has_pairwise(r, IEEE80211_CIPHER_CCMP)
        && (ieee80211_rsn_has_akm(r, IEEE80211_AKM_PSK)
            || ieee80211_rsn_has_akm(r, IEEE80211_AKM_PSK_SHA256))
        && (r->group == IEEE80211_CIPHER_CCMP
            || r->group == IEEE80211_CIPHER_TKIP)
        && !(r->capabilities & IEEE80211_RSN_CAP_MFPR);
}

static bool open_network(const struct ieee80211_bss *b)
{
    return !(b->capability & IEEE80211_CAP_PRIVACY) && !b->rsn.present;
}

int station_worth(int rssi, unsigned channel)
{
    return channel > 14u && rssi >= STATION_CLEAR ? rssi + STATION_BAND_5 : rssi;
}

static bool asked_for(const struct station *s, const struct ieee80211_bss *b)
{
    return b->ssid_length == s->want_ssid_length
           && memcmp(b->ssid, s->want_ssid, b->ssid_length) == 0;
}

static bool shunned(const struct station *s, const uint8_t bssid[IEEE80211_ADDR])
{
    unsigned i;

    for (i = 0; i < s->shunned_count; i++) {
        if (memcmp(s->shunned[i], bssid, IEEE80211_ADDR) == 0) {
            return true;
        }
    }
    return false;
}

/* The best access point heard that the station can join, one not shunned,
 * or NULL. */
static const struct ieee80211_bss *best_heard(const struct station *s)
{
    const struct ieee80211_bss *best = 0;
    unsigned i;

    for (i = 0; i < s->result_count; i++) {
        const struct ieee80211_bss *b = &s->results[i];

        if (asked_for(s, b) && !shunned(s, b->bssid)
            && (s->secured ? rsn_joinable(b) : open_network(b))
            && (best == 0 || station_worth(b->rssi, b->channel)
                             > station_worth(best->rssi, best->channel))) {
            best = b;
        }
    }
    return best;
}

/*
 * The scan is over. A scan alone says so; a connection chooses the
 * strongest network of its name it can join, and when there is none says
 * why in the terms a person needs: not there, needs a password, or
 * secured in a way this station does not speak.
 *
 * A passphrase given and only an open network of that name found is a
 * refusal: joining it would let anyone with that name in the air take
 * the connection the person meant to be secured.
 */
static void scan_over(struct station *s, struct station_out *out,
                      uint64_t now)
{
    const struct ieee80211_bss *best = 0;
    bool any = false, any_open = false;

    act(out, STATION_ACT_SCAN_DONE);
    s->deadline = 0;

    if (!s->connecting) {
        s->state = STATION_IDLE;
        s->reason = STATION_REASON_NONE;
        return;
    }

    for (unsigned i = 0; i < s->result_count; i++) {
        if (asked_for(s, &s->results[i])) {
            any = true;
            any_open = any_open || open_network(&s->results[i]);
        }
    }
    best = best_heard(s);

    if (best != 0) {
        join(s, out, best, now);
    } else if (!any) {
        leave(s, out, STATION_REASON_NOT_FOUND, 0, 0);
    } else if (!s->secured) {
        leave(s, out, STATION_REASON_NEEDS_PASSWORD, 0, 0);
    } else if (any_open) {
        leave(s, out, STATION_REASON_SECURITY_MISMATCH, 0, 0);
    } else {
        leave(s, out, STATION_REASON_UNSUPPORTED, 0, 0);
    }
}

/* Keep what a beacon or probe response said, once per BSSID; the table
 * full, a stronger network takes the weakest one's place. */
static void remember(struct station *s, const struct ieee80211_bss *b)
{
    unsigned weakest = 0;

    for (unsigned i = 0; i < s->result_count; i++) {
        struct ieee80211_bss *r = &s->results[i];

        if (memcmp(r->bssid, b->bssid, IEEE80211_ADDR) == 0) {
            /* A hidden network's beacon does not wipe the name its probe
             * response gave. */
            if (b->hidden && !r->hidden) {
                r->rssi = b->rssi;
            } else {
                *r = *b;
            }
            return;
        }
        if (r->rssi < s->results[weakest].rssi) {
            weakest = i;
        }
    }

    if (s->result_count < STATION_RESULTS_MAX) {
        s->results[s->result_count++] = *b;
    } else if (b->rssi > s->results[weakest].rssi) {
        s->results[weakest] = *b;
    }
}

static void send_auth(struct station *s, struct station_out *out,
                      uint64_t now)
{
    unsigned slot;
    uint8_t *f = frame_slot(out, &slot);

    s->tries++;
    if (f != 0) {
        sent(out, STATION_ACT_SEND_MGMT, slot,
             ieee80211_build_auth_open(f, STATION_FRAME_MAX, s->bss.bssid,
                                       s->config.addr, next_sequence(s)));
    }
    timer(s, out, now + s->config.auth_timeout);
}

static void send_assoc(struct station *s, struct station_out *out,
                       uint64_t now)
{
    uint8_t rates[IEEE80211_RATES_MAX];
    unsigned slot, rate_count = rates_on(s, s->bss.channel, rates);
    uint8_t *f = frame_slot(out, &slot);

    /* ESS, privacy when the network has it, and the preamble and slot the
     * access point offers (9.4.1.4), as Linux's mac80211 sets them. */
    uint16_t capability = (uint16_t)(IEEE80211_CAP_ESS
        | (s->bss.capability & (IEEE80211_CAP_PRIVACY
                                | IEEE80211_CAP_SHORT_PREAMBLE
                                | IEEE80211_CAP_SHORT_SLOT)));

    s->tries++;
    if (f != 0) {
        unsigned n = ieee80211_build_assoc_req(f, STATION_FRAME_MAX, s->bss.bssid,
                                               s->config.addr, capability,
                                               LISTEN_INTERVAL, s->bss.ssid,
                                               s->bss.ssid_length, rates,
                                               rate_count, s->own_rsn,
                                               s->own_rsn_length, next_sequence(s));

        /* 802.11n, where both sides have it. */
        if (n != 0 && s->config.ht.streams != 0 && s->bss.ht && s->bss.wmm) {
            n += ieee80211_put_ht(f + n, STATION_FRAME_MAX - n, &s->config.ht);
        }
        sent(out, STATION_ACT_SEND_MGMT, slot, n);
    }
    timer(s, out, now + s->config.assoc_timeout);
}

/*
 * Join `b`: its channel, and authentication's first frame. For a secured
 * network the station's RSN element is decided here, because the
 * association request and message 2 must carry the same one: the
 * network's group cipher, CCMP, and PSK where it is offered, PSK-SHA256
 * where it is the only one.
 */
static void join(struct station *s, struct station_out *out,
                 const struct ieee80211_bss *b, uint64_t now)
{
    s->bss = *b;
    s->tries = 0;
    s->aid = 0;
    s->msg1s = 0;
    s->own_rsn_length = 0;
    s->akm = 0;

    if (s->secured) {
        s->akm = ieee80211_rsn_has_akm(&b->rsn, IEEE80211_AKM_PSK)
               ? IEEE80211_AKM_PSK : IEEE80211_AKM_PSK_SHA256;
        s->own_rsn_length = ieee80211_build_rsn(s->own_rsn, sizeof s->own_rsn,
                                                b->rsn.group,
                                                IEEE80211_CIPHER_CCMP,
                                                s->akm, 0);
    }

    s->state = STATION_AUTHENTICATING;
    tune(out, b->channel);
    send_auth(s, out, now);
}

static void start_scan(struct station *s, struct station_out *out,
                       uint64_t now)
{
    s->result_count = 0;
    s->scan_index = 0;
    s->state = STATION_SCANNING;
    s->reason = STATION_REASON_NONE;
    s->code = 0;

    if (s->config.channel_count == 0) {
        scan_over(s, out, now);
        return;
    }
    scan_channel(s, out, now);
}

static bool for_us(const struct station *s, const uint8_t *addr1)
{
    return memcmp(addr1, s->config.addr, IEEE80211_ADDR) == 0
        || memcmp(addr1, BROADCAST, IEEE80211_ADDR) == 0;
}

static bool from_bss(const struct station *s, const uint8_t *addr)
{
    return memcmp(addr, s->bss.bssid, IEEE80211_ADDR) == 0;
}

/*
 * The access point did not answer, or refused: another of the same name is
 * scanned for, and the attempt ends as `leave` says when none is left.
 */
static void another(struct station *s, struct station_out *out,
                    enum station_reason reason, uint16_t code, uint16_t deauth,
                    uint64_t now)
{
    if (s->shunned_count < STATION_SHUNNED_MAX) {
        memcpy(s->shunned[s->shunned_count++], s->bss.bssid, IEEE80211_ADDR);
        if (best_heard(s) != 0) {
            if (deauth != 0) {
                send_deauth(s, out, deauth);
            }
            act(out, STATION_ACT_NEXT);
            start_scan(s, out, now);
            return;
        }
    }
    leave(s, out, reason, code, deauth);
}

static void on_frame(struct station *s, const struct station_event *e,
                     struct station_out *out)
{
    struct ieee80211_hdr h;

    if (ieee80211_parse_header(e->data, e->length, &h) != IEEE80211_OK
        || h.type != IEEE80211_TYPE_MGMT) {
        return;
    }

    switch (h.subtype) {
    case IEEE80211_BEACON:
    case IEEE80211_PROBE_RESP: {
        struct ieee80211_bss b;

        if (s->state != STATION_SCANNING
            || ieee80211_parse_beacon(e->data, e->length, e->rssi, &b)
               != IEEE80211_OK) {
            return;
        }
        if (b.channel == 0) {
            b.channel = e->channel;
        }
        remember(s, &b);
        return;
    }

    case IEEE80211_AUTH: {
        struct ieee80211_auth a;

        if (s->state != STATION_AUTHENTICATING || !for_us(s, h.addr1)
            || ieee80211_parse_auth(e->data, e->length, &a) != IEEE80211_OK
            || !from_bss(s, a.from) || a.algorithm != IEEE80211_AUTH_OPEN
            || a.transaction != 2u) {
            return;
        }
        if (a.status != IEEE80211_STATUS_SUCCESS) {
            another(s, out, STATION_REASON_AUTH_REJECTED, a.status, 0, e->now);
            return;
        }
        s->state = STATION_ASSOCIATING;
        s->tries = 0;
        send_assoc(s, out, e->now);
        return;
    }

    case IEEE80211_ASSOC_RESP:
    case 3u: {                                 /* reassociation response */
        struct ieee80211_assoc_resp a;

        if (s->state != STATION_ASSOCIATING || !for_us(s, h.addr1)
            || ieee80211_parse_assoc_resp(e->data, e->length, &a)
               != IEEE80211_OK
            || !from_bss(s, a.from)) {
            return;
        }
        if (a.status != IEEE80211_STATUS_SUCCESS) {
            another(s, out, STATION_REASON_ASSOC_REJECTED, a.status,
                    IEEE80211_REASON_UNSPECIFIED, e->now);
            return;
        }
        s->aid = a.aid;

        if (!s->secured) {
            s->state = STATION_CONNECTED;
            s->deadline = 0;
            memcpy(act(out, STATION_ACT_LINK_UP)->addr, s->bss.bssid,
                   IEEE80211_ADDR);
            return;
        }

        if (!eapol_supplicant_start(&s->supplicant, s->crypto, s->pmk,
                                    s->bss.bssid, s->config.addr, s->akm,
                                    s->own_rsn, s->own_rsn_length,
                                    s->bss.rsn_element,
                                    s->bss.rsn_element_length)) {
            leave(s, out, STATION_REASON_UNSUPPORTED, 0,
                  IEEE80211_REASON_UNSPECIFIED);
            return;
        }
        s->state = STATION_HANDSHAKE;
        timer(s, out, e->now + s->config.handshake_timeout);
        return;
    }

    case IEEE80211_DEAUTH:
    case IEEE80211_DISASSOC: {
        struct ieee80211_leave l;
        enum station_reason why;

        if (s->state < STATION_AUTHENTICATING
            || ieee80211_parse_leave(e->data, e->length, &l) != IEEE80211_OK
            || !from_bss(s, l.from) || !for_us(s, l.to)) {
            return;
        }

        why = l.deauth ? STATION_REASON_DEAUTHENTICATED
                       : STATION_REASON_DISASSOCIATED;

        /* An access point that took message 2's MIC for wrong resends
         * message 1 a few times and then sends the station away, with
         * reason 15 or, as hostapd does, 2. Reason 2 after a single
         * message 1 is one that still held an earlier connection of this
         * station's, and joining again works. */
        if (s->state == STATION_HANDSHAKE
            && ((l.reason == IEEE80211_REASON_4WAY_TIMEOUT && s->msg1s >= 1)
                || (l.reason == IEEE80211_REASON_PREV_AUTH_INVALID && s->msg1s >= 2))) {
            why = STATION_REASON_WRONG_PASSWORD;
        }

        leave(s, out, why, l.reason, 0);
        return;
    }

    default:
        return;
    }
}

/* An EAPOL frame to the access point, as Ethernet II: the driver sends it
 * as any data frame, encrypted once a key is in. */
static void send_eapol(struct station *s, struct station_out *out,
                       const uint8_t *eapol, unsigned length)
{
    unsigned slot;
    uint8_t *f = frame_slot(out, &slot);

    if (f == 0 || length > STATION_FRAME_MAX - 14u) {
        if (f != 0) {
            out->frames--;
        }
        return;
    }

    memcpy(f, s->bss.bssid, IEEE80211_ADDR);
    memcpy(f + 6, s->config.addr, IEEE80211_ADDR);
    put_be16(f + 12, IEEE80211_ETHERTYPE_EAPOL);
    memcpy(f + 14, eapol, length);
    sent(out, STATION_ACT_SEND_EAPOL, slot, 14u + length);
}

static void install(struct station *s, struct station_out *out,
                    const struct eapol_install *k)
{
    if (k->pairwise) {
        struct station_action *a = act(out, STATION_ACT_INSTALL_PAIRWISE);

        memcpy(a->addr, s->bss.bssid, IEEE80211_ADDR);
        a->cipher = IEEE80211_CIPHER_CCMP;
        memcpy(a->key, k->tk, 16);
        a->key_length = 16;
    }

    if (k->group) {
        struct station_action *a = act(out, STATION_ACT_INSTALL_GROUP);

        memcpy(a->addr, s->bss.bssid, IEEE80211_ADDR);
        a->cipher = s->bss.rsn.group;
        memcpy(a->key, k->gtk, k->gtk_length);
        a->key_length = k->gtk_length;
        a->key_index = k->gtk_index;
        memcpy(a->rsc, k->rsc, 8);
    }
}

/*
 * A frame of the handshake. What fails it:
 *
 *   - a MIC that is wrong on message 3 is a PMK that differs from the
 *     access point's, which is a wrong passphrase. Only an access point
 *     that knows the passphrase could have sent a good message 1 to begin
 *     with, so the station gives up at once and does not wait out the
 *     timer. Once connected, a bad MIC is somebody else's frame and is
 *     dropped;
 *   - an RSN element different from the beacon's is a downgrade in
 *     progress, and 12.7.6.4 says to leave with reason 17;
 *   - no GTK, or key data that does not unwrap under a good MIC, is an
 *     access point this station cannot work with.
 *
 * Everything else - a replayed counter, an ANonce of an older message 1,
 * a frame cut short - is dropped and the handshake goes on.
 */
static void on_eapol(struct station *s, const struct station_event *e,
                     struct station_out *out)
{
    uint8_t reply[STATION_FRAME_MAX];
    struct eapol_install k;
    unsigned reply_length;
    int what, r;

    /* An open network has no keys, and no supplicant to give a frame to. */
    if (!s->secured || (s->state != STATION_HANDSHAKE && s->state != STATION_CONNECTED)
        || !from_bss(s, e->from)) {
        return;
    }

    r = eapol_supplicant_receive(&s->supplicant, e->data, e->length,
                                 e->snonce, reply, sizeof reply - 14u,
                                 &reply_length, &what, &k);

    if (r == EAPOL_OK) {
        send_eapol(s, out, reply, reply_length);
        install(s, out, &k);

        if (what == EAPOL_SENT_MSG2) {
            s->msg1s++;
        } else if (what == EAPOL_SENT_MSG4 && s->state == STATION_HANDSHAKE) {
            s->state = STATION_CONNECTED;
            s->deadline = 0;
            memcpy(act(out, STATION_ACT_LINK_UP)->addr, s->bss.bssid,
                   IEEE80211_ADDR);
        }
        return;
    }

    if (s->state != STATION_HANDSHAKE) {
        return;
    }

    switch (r) {
    case EAPOL_EMIC:
        leave(s, out, STATION_REASON_WRONG_PASSWORD, 0,
              IEEE80211_REASON_4WAY_TIMEOUT);
        return;
    case EAPOL_EIE:
        leave(s, out, STATION_REASON_HANDSHAKE_FAILED,
              IEEE80211_REASON_IE_DIFFERENT, IEEE80211_REASON_IE_DIFFERENT);
        return;
    case EAPOL_EUNWRAP:
    case EAPOL_ENOGTK:
        leave(s, out, STATION_REASON_HANDSHAKE_FAILED, 0,
              IEEE80211_REASON_UNSPECIFIED);
        return;
    default:
        return;
    }
}

static void on_timer(struct station *s, const struct station_event *e,
                     struct station_out *out)
{
    if (s->deadline == 0 || e->now < s->deadline) {
        return;
    }
    s->deadline = 0;

    switch (s->state) {
    case STATION_SCANNING:
        if (++s->scan_index < s->config.channel_count) {
            scan_channel(s, out, e->now);
        } else {
            scan_over(s, out, e->now);
        }
        return;

    case STATION_AUTHENTICATING:
        if (s->tries < s->config.tries) {
            send_auth(s, out, e->now);
        } else {
            another(s, out, STATION_REASON_AUTH_TIMEOUT, 0, 0, e->now);
        }
        return;

    case STATION_ASSOCIATING:
        if (s->tries < s->config.tries) {
            send_assoc(s, out, e->now);
        } else {
            another(s, out, STATION_REASON_ASSOC_TIMEOUT, 0,
                    IEEE80211_REASON_UNSPECIFIED, e->now);
        }
        return;

    case STATION_HANDSHAKE:
        /* Message 1 came again and message 3 never did: the access point did
         * not like message 2's MIC, which is the passphrase. */
        leave(s, out, s->msg1s >= 2 ? STATION_REASON_WRONG_PASSWORD
                                  : STATION_REASON_HANDSHAKE_TIMEOUT,
              0, IEEE80211_REASON_4WAY_TIMEOUT);
        return;

    default:
        return;
    }
}

void station_step(struct station *s, const struct station_event *e,
                  struct station_out *out)
{
    /* The frames' bytes are left as they are: only `frame_length` of a
     * slot a send names is ever read. */
    out->count = 0;
    out->frames = 0;
    memset(out->frame_length, 0, sizeof out->frame_length);

    switch (e->kind) {
    case STATION_EV_SCAN:
        if (s->state == STATION_IDLE) {
            s->connecting = false;
            start_scan(s, out, e->now);
        }
        return;

    case STATION_EV_CONNECT:
        if (e->ssid_length == 0 || e->ssid_length > IEEE80211_SSID_MAX) {
            return;
        }
        if (s->state != STATION_IDLE) {
            leave(s, out, STATION_REASON_USER, 0, IEEE80211_REASON_LEAVING);
        }
        s->connecting = true;
        s->shunned_count = 0;
        memcpy(s->want_ssid, e->ssid, e->ssid_length);
        s->want_ssid_length = e->ssid_length;
        s->secured = e->secured;
        memcpy(s->pmk, e->pmk, EAPOL_PMK);
        start_scan(s, out, e->now);
        return;

    case STATION_EV_DISCONNECT:
        if (s->state != STATION_IDLE) {
            leave(s, out, STATION_REASON_USER, 0, IEEE80211_REASON_LEAVING);
        }
        return;

    case STATION_EV_FRAME:
        on_frame(s, e, out);
        return;

    case STATION_EV_EAPOL:
        on_eapol(s, e, out);
        return;

    case STATION_EV_TIMER:
        on_timer(s, e, out);
        return;
    }
}
