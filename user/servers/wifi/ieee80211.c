/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * 802.11's frames, read and built. `ieee80211.h` says what and why; the
 * section numbers are IEEE Std 802.11-2020's.
 *
 * 802.11 is little-endian in its fixed fields (9.2.2), and the suites in an
 * RSN element are an OUI written most significant byte first followed by a
 * type, which `suite` reads as one big-endian number.
 */

#include "ieee80211.h"

#include <string.h>

/* `user/include/bytes.h`, by its path from here: the host test compiles this
 * file with no include path for it. */
#include "../../include/bytes.h"

static const uint8_t BROADCAST[IEEE80211_ADDR] = {
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF
};

/* RFC 1042's SNAP header, and Bridge-Tunnel's (802.1H), which some access
 * points use for AppleTalk's and IPX's ethertypes. */
static const uint8_t SNAP_RFC1042[6] = { 0xAA, 0xAA, 0x03, 0x00, 0x00, 0x00 };
static const uint8_t SNAP_BRIDGE[6]  = { 0xAA, 0xAA, 0x03, 0x00, 0x00, 0xF8 };

/* The old WPA element: vendor 00-50-F2, type 1. */
static const uint8_t WPA1_OUI[4] = { 0x00, 0x50, 0xF2, 0x01 };
static const uint8_t WMM_OUI[4] = { 0x00, 0x50, 0xF2, 0x02 };

int ieee80211_parse_header(const uint8_t *frame, unsigned length,
                           struct ieee80211_hdr *out)
{
    unsigned need;

    memset(out, 0, sizeof *out);

    if (length < 10u) {
        return IEEE80211_ESHORT;
    }

    /* Protocol version in bits 1:0, which is 0 in every frame so far
     * (9.2.4.1.2); anything else is a frame this cannot read. */
    if ((frame[0] & 0x03u) != 0) {
        return IEEE80211_EMALFORMED;
    }

    out->type = (uint8_t)((frame[0] >> 2) & 0x03u);
    out->subtype = (uint8_t)(frame[0] >> 4);
    out->flags = frame[1];
    out->duration = get_le16(frame + 2);
    memcpy(out->addr1, frame + 4, IEEE80211_ADDR);

    if (out->type == 3u) {
        return IEEE80211_EMALFORMED;          /* reserved, or an extension */
    }

    /* A control frame is short and its shape is its subtype's; a station
     * reads none of them, so the receiver is all this gives. */
    if (out->type == IEEE80211_TYPE_CTRL) {
        out->length = 10u;
        return IEEE80211_OK;
    }

    need = IEEE80211_MGMT_HDR;

    if (out->type == IEEE80211_TYPE_DATA) {
        if ((out->flags & (IEEE80211_FC_TO_DS | IEEE80211_FC_FROM_DS))
            == (IEEE80211_FC_TO_DS | IEEE80211_FC_FROM_DS)) {
            out->has_addr4 = true;
            need += IEEE80211_ADDR;
        }

        /* The QoS subtypes are the ones with bit 3 set (9.2.4.1.3). */
        if (out->subtype & 0x08u) {
            out->qos = true;
            need += 2u;
        }
    }

    /* The HT Control field is there in a QoS data frame or a management
     * frame whose Order bit is set (9.2.4.1.10). */
    if ((out->flags & IEEE80211_FC_ORDER)
        && (out->qos || out->type == IEEE80211_TYPE_MGMT)) {
        need += 4u;
    }

    if (length < need) {
        return IEEE80211_ESHORT;
    }

    memcpy(out->addr2, frame + 10, IEEE80211_ADDR);
    memcpy(out->addr3, frame + 16, IEEE80211_ADDR);
    out->fragment = (uint8_t)(frame[22] & 0x0Fu);
    out->sequence = (uint16_t)(get_le16(frame + 22) >> 4);

    if (out->has_addr4) {
        memcpy(out->addr4, frame + 24, IEEE80211_ADDR);
    }

    if (out->qos) {
        out->qos_control = get_le16(frame + (out->has_addr4 ? 30u : 24u));
    }

    out->length = need;

    return IEEE80211_OK;
}

/* A management frame of `subtype` whose body is at least `body` bytes. */
static int mgmt_header(const uint8_t *frame, unsigned length, unsigned subtype,
                       unsigned body, struct ieee80211_hdr *h)
{
    int r = ieee80211_parse_header(frame, length, h);

    if (r != IEEE80211_OK) {
        return r;
    }

    if (h->type != IEEE80211_TYPE_MGMT || h->subtype != subtype) {
        return IEEE80211_ETYPE;
    }

    if (length - h->length < body) {
        return IEEE80211_ESHORT;
    }

    return IEEE80211_OK;
}

static uint32_t suite(const uint8_t *p)
{
    return get_be32(p);
}

bool ieee80211_rsn_has_pairwise(const struct ieee80211_rsn *r, uint32_t s)
{
    for (unsigned i = 0; i < r->pairwise_count; i++) {
        if (r->pairwise[i] == s) {
            return true;
        }
    }
    return false;
}

bool ieee80211_rsn_has_akm(const struct ieee80211_rsn *r, uint32_t s)
{
    for (unsigned i = 0; i < r->akm_count; i++) {
        if (r->akm[i] == s) {
            return true;
        }
    }
    return false;
}

/*
 * A count and that many suites, at `*at`. The whole list has to be in the
 * element; the first `IEEE80211_SUITES_MAX` are kept.
 */
static int suite_list(const uint8_t *body, unsigned length, unsigned *at,
                      uint32_t *list, unsigned *kept)
{
    unsigned count;

    if (length - *at < 2u) {
        return IEEE80211_EMALFORMED;
    }

    count = get_le16(body + *at);
    *at += 2u;

    if (count == 0 || count > (length - *at) / 4u) {
        return IEEE80211_EMALFORMED;
    }

    *kept = 0;
    for (unsigned i = 0; i < count; i++) {
        if (*kept < IEEE80211_SUITES_MAX) {
            list[(*kept)++] = suite(body + *at);
        }
        *at += 4u;
    }

    return IEEE80211_OK;
}

int ieee80211_parse_rsn(const uint8_t *body, unsigned length,
                        struct ieee80211_rsn *out)
{
    unsigned at = 2;
    int r;

    memset(out, 0, sizeof *out);

    if (length < 2u) {
        return IEEE80211_EMALFORMED;
    }

    out->version = get_le16(body);
    if (out->version != 1u) {
        return IEEE80211_EMALFORMED;
    }

    /* The defaults for whatever the element stops before (9.4.2.24.1). */
    out->present = true;
    out->group = IEEE80211_CIPHER_CCMP;
    out->pairwise_count = 1;
    out->pairwise[0] = IEEE80211_CIPHER_CCMP;
    out->akm_count = 1;
    out->akm[0] = IEEE80211_AKM_8021X;

    if (at == length) {
        return IEEE80211_OK;
    }
    if (length - at < 4u) {
        return IEEE80211_EMALFORMED;
    }
    out->group = suite(body + at);
    at += 4u;

    if (at == length) {
        return IEEE80211_OK;
    }
    r = suite_list(body, length, &at, out->pairwise, &out->pairwise_count);
    if (r != IEEE80211_OK) {
        return r;
    }

    if (at == length) {
        return IEEE80211_OK;
    }
    r = suite_list(body, length, &at, out->akm, &out->akm_count);
    if (r != IEEE80211_OK) {
        return r;
    }

    if (at == length) {
        return IEEE80211_OK;
    }
    if (length - at < 2u) {
        return IEEE80211_EMALFORMED;
    }
    out->capabilities = get_le16(body + at);
    at += 2u;

    if (at == length) {
        return IEEE80211_OK;
    }
    if (length - at < 2u) {
        return IEEE80211_EMALFORMED;
    }
    out->pmkid_count = get_le16(body + at);
    at += 2u;
    if (out->pmkid_count > (length - at) / 16u) {
        return IEEE80211_EMALFORMED;
    }
    at += out->pmkid_count * 16u;

    if (at == length) {
        return IEEE80211_OK;
    }
    if (length - at < 4u) {
        return IEEE80211_EMALFORMED;
    }
    out->group_mgmt = suite(body + at);

    /* Anything after the group management cipher is a later revision's,
     * and is left alone. */
    return IEEE80211_OK;
}

static void add_rates(struct ieee80211_bss *b, const uint8_t *p, unsigned n)
{
    for (unsigned i = 0; i < n && b->rate_count < IEEE80211_RATES_MAX; i++) {
        b->rates[b->rate_count++] = p[i];
    }
}

/*
 * The elements after the fixed fields. Each is an ID, a length and that
 * many bytes; the first of each kind is the one read, as Linux's
 * `cfg80211_find_elem` finds it. An element that runs past the frame
 * spoils the frame: what is after it cannot be trusted to be elements.
 */
static int elements(const uint8_t *p, unsigned length,
                    struct ieee80211_bss *b)
{
    bool ssid = false, ds = false, ht_op = false, rsn = false;
    bool rates = false, ext = false;
    unsigned at = 0;
    uint8_t ht_channel = 0;

    while (at < length) {
        unsigned id, n;
        const uint8_t *e;

        if (length - at < 2u) {
            return IEEE80211_EMALFORMED;
        }
        id = p[at];
        n = p[at + 1];
        if (n > length - at - 2u) {
            return IEEE80211_EMALFORMED;
        }
        e = p + at + 2;

        switch (id) {
        case IEEE80211_EID_SSID:
            if (n > IEEE80211_SSID_MAX) {
                return IEEE80211_EMALFORMED;
            }
            if (!ssid) {
                ssid = true;
                memcpy(b->ssid, e, n);
                b->ssid_length = (uint8_t)n;
            }
            break;

        case IEEE80211_EID_RATES:
            if (!rates) {
                rates = true;
                add_rates(b, e, n);
            }
            break;

        case IEEE80211_EID_EXT_RATES:
            if (!ext) {
                ext = true;
                add_rates(b, e, n);
            }
            break;

        case IEEE80211_EID_DS:
            if (n != 1u) {
                return IEEE80211_EMALFORMED;
            }
            if (!ds) {
                ds = true;
                b->channel = e[0];
            }
            break;

        case IEEE80211_EID_TIM:
            if (n < 4u) {
                return IEEE80211_EMALFORMED;
            }
            b->dtim_count = e[0];
            b->dtim_period = e[1];
            break;

        case IEEE80211_EID_HT_CAP:
            /* 26 bytes: what it can do, the A-MPDU parameters, then a bit
             * for each rate (9.4.2.55). */
            if (n >= 26u) {
                b->ht = true;
                b->ht_ampdu = e[2];
                b->ht_mcs[0] = e[3];
                b->ht_mcs[1] = e[4];
            }
            break;

        case IEEE80211_EID_HT_OP:
            /* 22 bytes, the primary channel first (9.4.2.56). */
            if (n < 1u) {
                return IEEE80211_EMALFORMED;
            }
            if (!ht_op) {
                ht_op = true;
                ht_channel = e[0];
                b->ht_protection = n > 2u ? e[2] & 3u : 0u;
            }
            break;

        case IEEE80211_EID_RSN:
            if (!rsn) {
                int r = ieee80211_parse_rsn(e, n, &b->rsn);

                if (r != IEEE80211_OK) {
                    return r;
                }
                rsn = true;
                memcpy(b->rsn_element, p + at, n + 2u);
                b->rsn_element_length = n + 2u;
            }
            break;

        case IEEE80211_EID_VENDOR:
            if (n >= 4u && memcmp(e, WPA1_OUI, 4) == 0) {
                b->wpa1 = true;
            }
            if (n >= 5u && memcmp(e, WMM_OUI, 4) == 0) {
                b->wmm = true;
            }
            break;

        default:
            break;
        }

        at += 2u + n;
    }

    if (b->channel == 0) {
        b->channel = ht_channel;
    }

    /* Hidden: no name, or a name of zeros its own length (some access
     * points keep the length and blank the bytes). */
    b->hidden = true;
    for (unsigned i = 0; i < b->ssid_length; i++) {
        if (b->ssid[i] != 0) {
            b->hidden = false;
        }
    }

    return IEEE80211_OK;
}

int ieee80211_parse_beacon(const uint8_t *frame, unsigned length, int rssi,
                           struct ieee80211_bss *out)
{
    struct ieee80211_hdr h;
    const uint8_t *body;
    int r;

    memset(out, 0, sizeof *out);

    r = ieee80211_parse_header(frame, length, &h);
    if (r != IEEE80211_OK) {
        return r;
    }
    if (h.type != IEEE80211_TYPE_MGMT
        || (h.subtype != IEEE80211_BEACON
            && h.subtype != IEEE80211_PROBE_RESP)) {
        return IEEE80211_ETYPE;
    }

    /* Timestamp 8, Beacon Interval 2, Capability Information 2. */
    if (length - h.length < 12u) {
        return IEEE80211_ESHORT;
    }

    body = frame + h.length;
    memcpy(out->bssid, h.addr3, IEEE80211_ADDR);
    out->timestamp = get_le64(body);
    out->beacon_interval = get_le16(body + 8);
    out->capability = get_le16(body + 10);
    out->rssi = rssi;

    r = elements(body + 12, length - h.length - 12u, out);
    if (r != IEEE80211_OK) {
        int keep = rssi;

        memset(out, 0, sizeof *out);
        out->rssi = keep;
    }

    return r;
}

int ieee80211_parse_auth(const uint8_t *frame, unsigned length,
                         struct ieee80211_auth *out)
{
    struct ieee80211_hdr h;
    const uint8_t *b;
    int r;

    memset(out, 0, sizeof *out);

    r = mgmt_header(frame, length, IEEE80211_AUTH, 6u, &h);
    if (r != IEEE80211_OK) {
        return r;
    }

    b = frame + h.length;
    memcpy(out->from, h.addr2, IEEE80211_ADDR);
    memcpy(out->bssid, h.addr3, IEEE80211_ADDR);
    out->algorithm = get_le16(b);
    out->transaction = get_le16(b + 2);
    out->status = get_le16(b + 4);

    return IEEE80211_OK;
}

int ieee80211_parse_assoc_resp(const uint8_t *frame, unsigned length,
                               struct ieee80211_assoc_resp *out)
{
    struct ieee80211_hdr h;
    const uint8_t *b;
    int r;

    memset(out, 0, sizeof *out);

    r = ieee80211_parse_header(frame, length, &h);
    if (r != IEEE80211_OK) {
        return r;
    }
    /* A reassociation response (subtype 3) has the same body. */
    if (h.type != IEEE80211_TYPE_MGMT
        || (h.subtype != IEEE80211_ASSOC_RESP && h.subtype != 3u)) {
        return IEEE80211_ETYPE;
    }
    if (length - h.length < 6u) {
        return IEEE80211_ESHORT;
    }

    b = frame + h.length;
    memcpy(out->from, h.addr2, IEEE80211_ADDR);
    out->capability = get_le16(b);
    out->status = get_le16(b + 2);
    out->aid = (uint16_t)(get_le16(b + 4) & 0x3FFFu);

    return IEEE80211_OK;
}

int ieee80211_parse_leave(const uint8_t *frame, unsigned length,
                          struct ieee80211_leave *out)
{
    struct ieee80211_hdr h;
    int r;

    memset(out, 0, sizeof *out);

    r = ieee80211_parse_header(frame, length, &h);
    if (r != IEEE80211_OK) {
        return r;
    }
    if (h.type != IEEE80211_TYPE_MGMT
        || (h.subtype != IEEE80211_DEAUTH
            && h.subtype != IEEE80211_DISASSOC)) {
        return IEEE80211_ETYPE;
    }
    if (length - h.length < 2u) {
        return IEEE80211_ESHORT;
    }

    memcpy(out->from, h.addr2, IEEE80211_ADDR);
    memcpy(out->to, h.addr1, IEEE80211_ADDR);
    out->deauth = h.subtype == IEEE80211_DEAUTH;
    out->reason = get_le16(frame + h.length);

    return IEEE80211_OK;
}

/* A management header: frame control, a duration of 0 (the radio fills
 * it), the three addresses, and the sequence number. */
static void put_mgmt(uint8_t *out, unsigned subtype, const uint8_t *a1,
                     const uint8_t *a2, const uint8_t *a3, uint16_t sequence)
{
    out[0] = (uint8_t)(IEEE80211_TYPE_MGMT << 2 | subtype << 4);
    out[1] = 0;
    put_le16(out + 2, 0);
    memcpy(out + 4, a1, IEEE80211_ADDR);
    memcpy(out + 10, a2, IEEE80211_ADDR);
    memcpy(out + 16, a3, IEEE80211_ADDR);
    put_le16(out + 22, (uint16_t)((sequence & 0x0FFFu) << 4));
}

/* The bytes SSID and rates take as elements, or 0 when they cannot be said. */
static unsigned ssid_rates_size(unsigned ssid_length, unsigned rate_count)
{
    unsigned n;

    if (ssid_length > IEEE80211_SSID_MAX || rate_count == 0
        || rate_count > 8u + 255u) {
        return 0;
    }

    n = 2u + ssid_length + 2u + (rate_count < 8u ? rate_count : 8u);
    if (rate_count > 8u) {
        n += 2u + rate_count - 8u;
    }
    return n;
}

static unsigned put_ssid_rates(uint8_t *p, const uint8_t *ssid,
                               unsigned ssid_length, const uint8_t *rates,
                               unsigned rate_count)
{
    unsigned at = 0, first = rate_count < 8u ? rate_count : 8u;

    p[at++] = IEEE80211_EID_SSID;
    p[at++] = (uint8_t)ssid_length;
    if (ssid_length != 0) {
        memcpy(p + at, ssid, ssid_length);
    }
    at += ssid_length;

    p[at++] = IEEE80211_EID_RATES;
    p[at++] = (uint8_t)first;
    memcpy(p + at, rates, first);
    at += first;

    if (rate_count > 8u) {
        p[at++] = IEEE80211_EID_EXT_RATES;
        p[at++] = (uint8_t)(rate_count - 8u);
        memcpy(p + at, rates + 8, rate_count - 8u);
        at += rate_count - 8u;
    }

    return at;
}

unsigned ieee80211_build_probe_req(uint8_t *out, unsigned room,
                                   const uint8_t sa[IEEE80211_ADDR],
                                   const uint8_t *ssid, unsigned ssid_length,
                                   const uint8_t *rates, unsigned rate_count,
                                   uint16_t sequence)
{
    unsigned elems = ssid_rates_size(ssid_length, rate_count);

    if (elems == 0 || room < IEEE80211_MGMT_HDR + elems) {
        return 0;
    }

    put_mgmt(out, IEEE80211_PROBE_REQ, BROADCAST, sa, BROADCAST, sequence);

    return IEEE80211_MGMT_HDR
           + put_ssid_rates(out + IEEE80211_MGMT_HDR, ssid, ssid_length,
                            rates, rate_count);
}

unsigned ieee80211_build_auth_open(uint8_t *out, unsigned room,
                                   const uint8_t bssid[IEEE80211_ADDR],
                                   const uint8_t sa[IEEE80211_ADDR],
                                   uint16_t sequence)
{
    if (room < IEEE80211_MGMT_HDR + 6u) {
        return 0;
    }

    put_mgmt(out, IEEE80211_AUTH, bssid, sa, bssid, sequence);
    put_le16(out + 24, IEEE80211_AUTH_OPEN);
    put_le16(out + 26, 1);                    /* transaction 1 */
    put_le16(out + 28, IEEE80211_STATUS_SUCCESS);

    return IEEE80211_MGMT_HDR + 6u;
}

unsigned ieee80211_build_assoc_req(uint8_t *out, unsigned room,
                                   const uint8_t bssid[IEEE80211_ADDR],
                                   const uint8_t sa[IEEE80211_ADDR],
                                   uint16_t capability, uint16_t listen,
                                   const uint8_t *ssid, unsigned ssid_length,
                                   const uint8_t *rates, unsigned rate_count,
                                   const uint8_t *rsn, unsigned rsn_length,
                                   uint16_t sequence)
{
    unsigned elems = ssid_rates_size(ssid_length, rate_count), at;

    /* The RSN element is passed whole, and has to be one: its ID, and a
     * length that is the rest of it. */
    if (rsn_length != 0
        && (rsn_length < 2u || rsn[0] != IEEE80211_EID_RSN
            || rsn[1] != rsn_length - 2u)) {
        return 0;
    }

    if (elems == 0 || room < IEEE80211_MGMT_HDR + 4u + elems + rsn_length) {
        return 0;
    }

    put_mgmt(out, IEEE80211_ASSOC_REQ, bssid, sa, bssid, sequence);
    put_le16(out + 24, capability);
    put_le16(out + 26, listen);
    at = 28u + put_ssid_rates(out + 28, ssid, ssid_length, rates, rate_count);

    if (rsn_length != 0) {
        memcpy(out + at, rsn, rsn_length);
        at += rsn_length;
    }

    return at;
}

unsigned ieee80211_build_deauth(uint8_t *out, unsigned room,
                                const uint8_t da[IEEE80211_ADDR],
                                const uint8_t sa[IEEE80211_ADDR],
                                const uint8_t bssid[IEEE80211_ADDR],
                                uint16_t reason, uint16_t sequence)
{
    if (room < IEEE80211_MGMT_HDR + 2u) {
        return 0;
    }

    put_mgmt(out, IEEE80211_DEAUTH, da, sa, bssid, sequence);
    put_le16(out + 24, reason);

    return IEEE80211_MGMT_HDR + 2u;
}

unsigned ieee80211_build_rsn(uint8_t *out, unsigned room, uint32_t group,
                             uint32_t pairwise, uint32_t akm,
                             uint16_t capabilities)
{
    if (room < 22u) {
        return 0;
    }

    out[0] = IEEE80211_EID_RSN;
    out[1] = 20;
    put_le16(out + 2, 1);                     /* version */
    put_be32(out + 4, group);
    put_le16(out + 8, 1);
    put_be32(out + 10, pairwise);
    put_le16(out + 14, 1);
    put_be32(out + 16, akm);
    put_le16(out + 20, capabilities);

    return 22u;
}

unsigned ieee80211_from_ethernet(uint8_t *out, unsigned room,
                                 const uint8_t *eth, unsigned eth_length,
                                 const uint8_t bssid[IEEE80211_ADDR],
                                 uint16_t sequence)
{
    unsigned payload;

    if (eth_length < 14u || get_be16(eth + 12) < 0x0600u) {
        return 0;
    }

    payload = eth_length - 14u;
    if (room < IEEE80211_MGMT_HDR + 8u || room - IEEE80211_MGMT_HDR - 8u < payload) {
        return 0;
    }

    /* Data, subtype 0, to the distribution system: BSSID, source,
     * destination (9.3.2.1, table 9-30). */
    out[0] = (uint8_t)(IEEE80211_TYPE_DATA << 2);
    out[1] = IEEE80211_FC_TO_DS;
    put_le16(out + 2, 0);
    memcpy(out + 4, bssid, IEEE80211_ADDR);
    memcpy(out + 10, eth + 6, IEEE80211_ADDR);
    memcpy(out + 16, eth, IEEE80211_ADDR);
    put_le16(out + 22, (uint16_t)((sequence & 0x0FFFu) << 4));

    memcpy(out + 24, SNAP_RFC1042, 6);
    memcpy(out + 30, eth + 12, 2);
    if (payload != 0) {
        memcpy(out + 32, eth + 14, payload);
    }

    return IEEE80211_MGMT_HDR + 8u + payload;
}

int ieee80211_to_ethernet(uint8_t *out, unsigned room,
                          const uint8_t *frame, unsigned length,
                          unsigned *out_length)
{
    struct ieee80211_hdr h;
    const uint8_t *llc;
    unsigned payload;
    int r;

    *out_length = 0;

    r = ieee80211_parse_header(frame, length, &h);
    if (r != IEEE80211_OK) {
        return r;
    }
    if (h.type != IEEE80211_TYPE_DATA) {
        return IEEE80211_ETYPE;
    }

    /* The no-data subtypes have bit 2 set: Null, QoS Null and the CF ones. */
    if (h.subtype & 0x04u) {
        return IEEE80211_ETYPE;
    }

    /* Only from the access point to this station. */
    if ((h.flags & (IEEE80211_FC_TO_DS | IEEE80211_FC_FROM_DS))
        != IEEE80211_FC_FROM_DS) {
        return IEEE80211_ETYPE;
    }

    if (h.flags & IEEE80211_FC_PROTECTED) {
        return IEEE80211_ETYPE;
    }

    /* Fragments are put together by the radio, or not at all here. */
    if ((h.flags & IEEE80211_FC_MORE_FRAG) || h.fragment != 0) {
        return IEEE80211_ETYPE;
    }

    /* A-MSDU Present, bit 7 of QoS Control (9.2.4.5.9). */
    if (h.qos && (h.qos_control & 0x0080u)) {
        return IEEE80211_ETYPE;
    }

    if (length - h.length < 8u) {
        return IEEE80211_ESHORT;
    }

    llc = frame + h.length;
    if (memcmp(llc, SNAP_RFC1042, 6) != 0 && memcmp(llc, SNAP_BRIDGE, 6) != 0) {
        return IEEE80211_EMALFORMED;
    }
    if (get_be16(llc + 6) < 0x0600u) {
        return IEEE80211_EMALFORMED;
    }

    payload = length - h.length - 8u;
    if (room < 14u || room - 14u < payload) {
        return IEEE80211_EROOM;
    }

    /* From the DS: receiver (us), transmitter (the BSSID), source. */
    memcpy(out, h.addr1, IEEE80211_ADDR);
    memcpy(out + 6, h.addr3, IEEE80211_ADDR);
    memcpy(out + 12, llc + 6, 2);
    if (payload != 0) {
        memcpy(out + 14, llc + 8, payload);
    }

    *out_length = 14u + payload;

    return IEEE80211_OK;
}

unsigned ieee80211_put_ht(uint8_t *out, unsigned room, const struct ieee80211_ht *ht)
{
    static const uint8_t wmm[9] = { IEEE80211_EID_VENDOR, 7, 0x00, 0x50, 0xF2, 2, 0, 1, 0 };

    if (room < IEEE80211_HT_ELEMENTS) {
        return 0;
    }
    memset(out, 0, IEEE80211_HT_ELEMENTS);
    out[0] = IEEE80211_EID_HT_CAP;
    out[1] = 26u;
    put_le16(out + 2, ht->capabilities);
    out[4] = ht->ampdu;
    out[5] = 0xFFu;
    out[6] = ht->streams > 1u ? 0xFFu : 0u;
    memcpy(out + 28, wmm, sizeof(wmm));

    return IEEE80211_HT_ELEMENTS;
}

bool ieee80211_asks_ht(const uint8_t *frame, unsigned length)
{
    unsigned at = IEEE80211_MGMT_HDR + 4u;

    if (length < at || frame[0] != (IEEE80211_ASSOC_REQ << 4)) {
        return false;
    }
    while (length - at >= 2u && frame[at + 1] <= length - at - 2u) {
        if (frame[at] == IEEE80211_EID_HT_CAP) {
            return true;
        }
        at += 2u + frame[at + 1];
    }
    return false;
}
