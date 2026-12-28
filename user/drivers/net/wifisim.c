/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A radio in software, with an access point and a small network behind
 * it. `wifisim.h` says what and why. Section numbers are IEEE Std
 * 802.11-2020's - 9.3.3 for the management frame bodies, 12.5.3 for CCMP,
 * 12.7.6 and 12.7.7 for the handshakes - and the RFCs' for what is behind
 * the access point: 826 for ARP, 791 and 1071 for IPv4 and its checksum,
 * 792 for ICMP, 768 for UDP, 2131 and 2132 for DHCP, 1035 for DNS, 9293
 * for TCP.
 */

#include "wifisim.h"

#include <string.h>

#include "../../include/bytes.h"
#include "../../kits/crypto/wpa.h"
#include "../../servers/wifi/eapol.h"
#include "../../servers/wifi/ieee80211.h"

/*
 * **The addresses**, all locally administered (02h first) so that none is
 * any real device's: the radio, the three BSSIDs after it, and the access
 * point's side of the network behind it. "KOSW" in the middle.
 */
static const uint8_t RADIO[6]  = { 0x02, 0x4B, 0x4F, 0x53, 0x57, 0x00 };
static const uint8_t ROUTER[6] = { 0x02, 0x4B, 0x4F, 0x53, 0x57, 0xFE };
static const uint8_t BROADCAST[6] = { 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };
static const uint8_t SNAP[6] = { 0xAA, 0xAA, 0x03, 0x00, 0x00, 0x00 };

/* 1, 2, 5.5 and 11 Mb/s basic, then 6 to 18 in Supported Rates and 24 to
 * 54 in Extended Supported Rates (9.4.2.3, 9.4.2.13). */
static const uint8_t RATES[8] = { 0x82, 0x84, 0x8B, 0x96, 0x0C, 0x12, 0x18, 0x24 };
static const uint8_t EXT_RATES[4] = { 0x30, 0x48, 0x60, 0x6C };

/* The status and reason codes the access point uses (9.4.1.7, 9.4.1.9). */
#define STATUS_UNSPECIFIED        1u
#define STATUS_NOT_SUPPORTED_ALG 13u
#define STATUS_INVALID_ELEMENT   40u
#define STATUS_INVALID_GROUP     41u
#define STATUS_INVALID_PAIRWISE  42u
#define STATUS_INVALID_AKMP      43u
#define REASON_CLASS2_NOT_AUTH    6u
#define REASON_CLASS3_NOT_ASSOC   7u

#define REASSOC_REQ   2u
#define REASSOC_RESP  3u

#define ETHERTYPE_IPV4  0x0800u
#define ETHERTYPE_ARP   0x0806u

#define PROTO_ICMP   1u
#define PROTO_TCP    6u
#define PROTO_UDP   17u

#define TCP_FIN  0x01u
#define TCP_SYN  0x02u
#define TCP_RST  0x04u
#define TCP_PSH  0x08u
#define TCP_ACK  0x10u

#define LAN_BROADCAST_IP 0x0A4D00FFu

/* The biggest IPv4 packet that fits a frame the radio carries sealed:
 * 24 header, 8 CCMP, 8 LLC/SNAP and 8 MIC around it. */
#define PACKET_MAX (WIFISIM_FRAME_MAX - 48u)

static bool same_addr(const uint8_t *a, const uint8_t *b)
{
    return memcmp(a, b, 6) == 0;
}

/* A group address has the I/G bit set: broadcast or multicast. */
static bool group_addr(const uint8_t *a)
{
    return (a[0] & 0x01u) != 0;
}

/* Bytes from the seed: the 802.11 PRF over a counter, so every ANonce,
 * GTK and initial sequence number is different and a test is repeatable. */
static void draw(struct wifisim *s, uint8_t *out, unsigned n)
{
    uint8_t counter[8];

    put_le64(counter, s->drawn++);
    wpa_prf_sha1(s->seed, sizeof s->seed, "Kosmos wifisim", counter,
                 sizeof counter, out, n);
}

static uint16_t next_sequence(struct wifisim *s)
{
    s->sequence = (uint16_t)((s->sequence + 1u) & 0x0FFFu);
    return s->sequence;
}

void wifisim_address(uint8_t out[6])
{
    memcpy(out, RADIO, 6);
}

void wifisim_start(struct wifisim *s, const uint8_t seed[32])
{
    static const char *const names[WIFISIM_BSS_COUNT] = {
        "Kosmos Open", "Kosmos WPA2", "Kosmos WPA2",
    };
    static const uint8_t channels[WIFISIM_BSS_COUNT] = { 1, 6, 36 };
    static const int rssi[WIFISIM_BSS_COUNT] = { -48, -52, -71 };

    memset(s, 0, sizeof *s);
    memcpy(s->seed, seed, sizeof s->seed);
    memcpy(s->radio, RADIO, 6);

    for (unsigned i = 0; i < WIFISIM_BSS_COUNT; i++) {
        struct wifisim_bss *b = &s->bss[i];

        memcpy(b->bssid, RADIO, 6);
        b->bssid[5] = (uint8_t)(i + 1u);
        b->ssid_length = (unsigned)strlen(names[i]);
        memcpy(b->ssid, names[i], b->ssid_length);
        b->channel = channels[i];
        b->rssi = rssi[i];
        b->secured = i != 0;

        if (b->secured) {
            b->rsn_length = ieee80211_build_rsn(b->rsn, sizeof b->rsn,
                                                IEEE80211_CIPHER_CCMP,
                                                IEEE80211_CIPHER_CCMP,
                                                IEEE80211_AKM_PSK, 0);
        }
    }

    /* Both `Kosmos WPA2`s share a name and a passphrase, so a PMK. */
    wpa_pmk(WIFISIM_PASSPHRASE, sizeof WIFISIM_PASSPHRASE - 1u,
            s->bss[1].ssid, s->bss[1].ssid_length, s->pmk);

    draw(s, s->gtk, sizeof s->gtk);
    s->gtk_index = 1;
    s->tcp.state = WIFISIM_TCP_LISTEN;
}

void wifisim_tune(struct wifisim *s, uint8_t channel)
{
    s->channel = channel;
}

/* ---- The air, from the access point to the radio --------------------- */

/* A frame the access point sent on `channel`, queued for the radio; when
 * the queue is full it is lost, as a frame on the air is when nobody
 * takes it in time. */
static void heard(struct wifisim *s, const uint8_t *frame, unsigned length,
                  int rssi, uint8_t channel)
{
    unsigned at;

    if (length > WIFISIM_FRAME_MAX || s->count == WIFISIM_QUEUE) {
        s->dropped++;
        return;
    }

    at = (s->head + s->count) % WIFISIM_QUEUE;
    memcpy(s->queue[at], frame, length);
    s->length[at] = (uint16_t)length;
    s->rssi[at] = (int8_t)rssi;
    s->on[at] = channel;
    s->count++;
}

static unsigned mgmt_header(struct wifisim *s, uint8_t *f, unsigned subtype,
                            const uint8_t *da, const struct wifisim_bss *b)
{
    f[0] = (uint8_t)(IEEE80211_TYPE_MGMT << 2 | subtype << 4);
    f[1] = 0;
    put_le16(f + 2, 0);
    memcpy(f + 4, da, 6);
    memcpy(f + 10, b->bssid, 6);
    memcpy(f + 16, b->bssid, 6);
    put_le16(f + 22, (uint16_t)(next_sequence(s) << 4));

    return IEEE80211_MGMT_HDR;
}

/*
 * A beacon or a probe response (9.3.3.2, 9.3.3.10): the timestamp, the
 * interval in TUs, the capabilities, then SSID, rates, the channel, a
 * beacon's TIM, RSN when secured, and the extended rates. The RSN element is the same bytes
 * message 3 carries, because a station holds them to each other.
 */
static void announce(struct wifisim *s, const struct wifisim_bss *b,
                     unsigned subtype, const uint8_t *da)
{
    uint8_t *f = s->tx;
    unsigned n = mgmt_header(s, f, subtype, da, b);
    uint16_t capability = (uint16_t)(IEEE80211_CAP_ESS
                                     | IEEE80211_CAP_SHORT_SLOT
                                     | (b->secured ? IEEE80211_CAP_PRIVACY : 0));

    put_le64(f + n, s->now * 1000u);         /* microseconds */
    put_le16(f + n + 8, WIFISIM_BEACON_MS);  /* a TU is 1.024 ms: near enough */
    put_le16(f + n + 10, capability);
    n += 12;

    f[n++] = IEEE80211_EID_SSID;
    f[n++] = (uint8_t)b->ssid_length;
    memcpy(f + n, b->ssid, b->ssid_length);
    n += b->ssid_length;

    f[n++] = IEEE80211_EID_RATES;
    f[n++] = sizeof RATES;
    memcpy(f + n, RATES, sizeof RATES);
    n += sizeof RATES;

    f[n++] = IEEE80211_EID_DS;
    f[n++] = 1;
    f[n++] = b->channel;

    if (subtype == IEEE80211_BEACON) {         /* a DTIM every third beacon */
        f[n++] = IEEE80211_EID_TIM;
        f[n++] = 4;
        f[n++] = (uint8_t)(WIFISIM_DTIM - 1u - s->now / WIFISIM_BEACON_MS % WIFISIM_DTIM);
        f[n++] = WIFISIM_DTIM;
        f[n++] = 0;                            /* no group traffic waiting */
        f[n++] = 0;
    }

    if (b->secured) {
        memcpy(f + n, b->rsn, b->rsn_length);
        n += b->rsn_length;
    }

    f[n++] = IEEE80211_EID_EXT_RATES;
    f[n++] = sizeof EXT_RATES;
    memcpy(f + n, EXT_RATES, sizeof EXT_RATES);
    n += sizeof EXT_RATES;

    heard(s, f, n, b->rssi, b->channel);
}

static void send_deauth(struct wifisim *s, const struct wifisim_bss *b,
                        const uint8_t *da, uint16_t reason)
{
    unsigned n = ieee80211_build_deauth(s->tx, sizeof s->tx, da, b->bssid,
                                        b->bssid, reason, next_sequence(s));

    if (n != 0) {
        heard(s, s->tx, n, b->rssi, b->channel);
        s->deauths++;
        s->last_deauth_reason = reason;
    }
}

static void forget(struct wifisim *s)
{
    memset(&s->client, 0, sizeof s->client);
}

static bool keyed(const struct wifisim_client *c)
{
    return c->state == WIFISIM_CLIENT_KEYED
        || c->state == WIFISIM_CLIENT_REKEYING;
}

static bool associated(const struct wifisim_client *c)
{
    return c->state >= WIFISIM_CLIENT_ASSOCIATED;
}

/*
 * An Ethernet frame from behind the access point to the station, as a
 * data frame from the distribution system (9.3.2.1): receiver, BSSID,
 * source, then LLC/SNAP and the ethertype. Sealed under the PTK once the
 * station has keys, or under the GTK when it is to a group address.
 * `payload` is never `s->tx`, which this builds in.
 */
static void deliver(struct wifisim *s, const uint8_t *da, const uint8_t *sa,
                    uint16_t ethertype, const uint8_t *payload, unsigned n)
{
    struct wifisim_client *c = &s->client;
    const struct wifisim_bss *b = &s->bss[c->bss];
    uint8_t *f = s->tx;
    bool seal = keyed(c);
    unsigned at, length;

    if (!associated(c) || (!group_addr(da) && !same_addr(da, c->addr))) {
        return;
    }
    if (n > WIFISIM_FRAME_MAX - IEEE80211_MGMT_HDR - 8u - 16u) {
        s->dropped++;
        return;
    }

    f[0] = (uint8_t)(IEEE80211_TYPE_DATA << 2);
    f[1] = IEEE80211_FC_FROM_DS;
    put_le16(f + 2, 0);
    memcpy(f + 4, da, 6);
    memcpy(f + 10, b->bssid, 6);
    memcpy(f + 16, sa, 6);
    put_le16(f + 22, (uint16_t)(next_sequence(s) << 4));

    /* Built where the plaintext lies in a sealed frame: after the room
     * for the CCMP header. */
    at = IEEE80211_MGMT_HDR + (seal ? 8u : 0u);
    memcpy(f + at, SNAP, 6);
    put_be16(f + at + 6, ethertype);
    if (n != 0) {
        memcpy(f + at + 8, payload, n);
    }
    length = at + 8u + n;

    if (seal) {
        long r = group_addr(da)
               ? wpa_ccmp_seal(s->gtk, f, 8u + n, ++s->gtk_pn, s->gtk_index)
               : wpa_ccmp_seal(c->ptk + WPA_TK_OFFSET, f, 8u + n,
                               ++c->tx_pn, 0);

        if (r < 0) {
            s->dropped++;
            return;
        }
        length = (unsigned)r;
        s->sealed++;
    }

    heard(s, f, length, b->rssi, b->channel);
}

/* ---- The authenticator ------------------------------------------------ */

/*
 * An EAPOL-Key frame to the station under a new replay counter, with its
 * MIC under the KCK when `with_mic`, and the answer awaited from now.
 */
static void send_key(struct wifisim *s, uint16_t info, uint16_t key_length,
                     const uint8_t *nonce, const uint8_t rsc[8],
                     const uint8_t *data, unsigned data_length, bool with_mic)
{
    struct wifisim_client *c = &s->client;
    uint8_t frame[EAPOL_FRAME_MAX], mic[EAPOL_MIC];
    unsigned n;

    c->replay++;
    n = eapol_build_key(frame, sizeof frame, info, key_length, c->replay,
                        nonce, rsc, data, data_length);
    if (n == 0) {
        return;
    }
    if (with_mic) {
        if (wpa_eapol_mic(c->ptk + WPA_KCK_OFFSET, frame, n, mic) != 0) {
            return;
        }
        memcpy(frame + EAPOL_MIC_OFFSET, mic, EAPOL_MIC);
    }

    deliver(s, c->addr, s->bss[c->bss].bssid, IEEE80211_ETHERTYPE_EAPOL,
            frame, n);
    c->tries++;
    c->deadline = s->now + WIFISIM_EAPOL_MS;
}

/*
 * Key data with a GTK in it, wrapped under the KEK (12.7.2): the RSN
 * element first when there is one (message 3 repeats the beacon's), the
 * GTK KDE - OUI 00-0F-AC, type 1, the key ID, a reserved byte, the key -
 * and padding to a multiple of eight, 0xDD then zeros. The bytes written,
 * or 0.
 */
static unsigned wrapped_gtk(struct wifisim *s, const uint8_t *rsn,
                            unsigned rsn_length, const uint8_t gtk[16],
                            uint8_t index, uint8_t *out)
{
    uint8_t plain[64];
    unsigned n = 0;

    if (rsn_length != 0) {
        memcpy(plain, rsn, rsn_length);
        n = rsn_length;
    }

    plain[n++] = IEEE80211_EID_VENDOR;
    plain[n++] = 6u + 16u;
    plain[n++] = 0x00;
    plain[n++] = 0x0F;
    plain[n++] = 0xAC;
    plain[n++] = 0x01;
    plain[n++] = (uint8_t)(index & 0x03u);
    plain[n++] = 0;
    memcpy(plain + n, gtk, 16);
    n += 16;

    if (n % 8u != 0) {
        plain[n++] = IEEE80211_EID_VENDOR;
        while (n % 8u != 0) {
            plain[n++] = 0;
        }
    }

    if (aes_key_wrap(s->client.ptk + WPA_KEK_OFFSET, WPA_KEK_BYTES, plain, n,
                     out) != 0) {
        return 0;
    }
    return n + 8u;
}

/* Message 1 (12.7.6.2): Pairwise and Ack, the ANonce, no MIC. Sent again
 * with the same ANonce, as hostapd does, so a late message 2 still fits. */
static void send_msg1(struct wifisim *s)
{
    send_key(s, EAPOL_INFO_PAIRWISE | EAPOL_INFO_ACK | EAPOL_VERSION_SHA1,
             16, s->client.anonce, 0, 0, 0, false);
    s->client.state = WIFISIM_CLIENT_MSG1_SENT;
}

/* Message 3 (12.7.6.4): Install, Ack, MIC, Secure, the ANonce again, the
 * GTK's counter as the RSC, and the RSN element and the GTK wrapped. */
static void send_msg3(struct wifisim *s)
{
    struct wifisim_client *c = &s->client;
    uint8_t data[80], rsc[8] = { 0 };
    unsigned n = wrapped_gtk(s, s->bss[c->bss].rsn, s->bss[c->bss].rsn_length,
                             s->gtk, s->gtk_index, data);

    if (n == 0) {
        return;
    }
    put_le64(rsc, s->gtk_pn);
    send_key(s, EAPOL_INFO_PAIRWISE | EAPOL_INFO_INSTALL | EAPOL_INFO_ACK
                | EAPOL_INFO_MIC | EAPOL_INFO_SECURE | EAPOL_INFO_ENCRYPTED
                | EAPOL_VERSION_SHA1,
             16, c->anonce, rsc, data, n, true);
    c->state = WIFISIM_CLIENT_MSG3_SENT;
}

/* Group key message 1 (12.7.7.2): Secure, Ack, MIC, the new GTK wrapped. */
static void send_group1(struct wifisim *s)
{
    struct wifisim_client *c = &s->client;
    uint8_t data[80];
    unsigned n = wrapped_gtk(s, 0, 0, c->next_gtk, c->next_gtk_index, data);

    if (n == 0) {
        return;
    }
    send_key(s, EAPOL_INFO_SECURE | EAPOL_INFO_ACK | EAPOL_INFO_MIC
                | EAPOL_INFO_ENCRYPTED | EAPOL_VERSION_SHA1,
             0, 0, 0, data, n, true);
    c->state = WIFISIM_CLIENT_REKEYING;
}

/*
 * An EAPOL frame from the station. Message 2 is where a wrong passphrase
 * shows: the PTK derived from this PMK does not give its MIC, the frame
 * is dropped, and message 1 goes again until the tries are spent and the
 * station is sent away with reason 15 (`wifisim_tick`) - message 3 is
 * never sent. Message 2's RSN element must be the one its association
 * request carried, or the station is sent away with reason 17 (12.7.6.3).
 */
static void authenticator(struct wifisim *s, const uint8_t *frame,
                          unsigned length)
{
    struct wifisim_client *c = &s->client;
    const struct wifisim_bss *b = &s->bss[c->bss];
    struct eapol_key k;
    uint16_t info;

    if (eapol_parse_key(frame, length, &k) != EAPOL_OK) {
        s->refused++;
        return;
    }
    info = k.info;

    if ((info & (EAPOL_INFO_ACK | EAPOL_INFO_REQUEST | EAPOL_INFO_ERROR))
        || !(info & EAPOL_INFO_MIC)
        || (info & EAPOL_INFO_VERSION) != EAPOL_VERSION_SHA1
        || k.replay != c->replay) {
        s->refused++;
        return;
    }

    if ((info & EAPOL_INFO_PAIRWISE) && !(info & EAPOL_INFO_SECURE)) {
        uint8_t ptk[WPA_PTK_CCMP_BYTES];
        struct eapol_kdes kd;

        if (c->state != WIFISIM_CLIENT_MSG1_SENT) {
            s->refused++;
            return;
        }
        wpa_ptk(s->pmk, b->bssid, c->addr, c->anonce, k.nonce, ptk,
                sizeof ptk);
        if (wpa_eapol_mic_check(ptk + WPA_KCK_OFFSET, frame, k.length) != 0) {
            s->mic_failures++;
            return;
        }
        if (eapol_parse_kdes(k.data, k.data_length, &kd) != EAPOL_OK
            || kd.rsn == 0 || kd.rsn_length != c->rsn_length
            || memcmp(kd.rsn, c->rsn, kd.rsn_length) != 0) {
            send_deauth(s, b, c->addr, IEEE80211_REASON_IE_DIFFERENT);
            forget(s);
            return;
        }
        memcpy(c->ptk, ptk, sizeof ptk);
        c->tries = 0;
        send_msg3(s);
        return;
    }

    if (info & EAPOL_INFO_PAIRWISE) {                /* message 4 */
        if (c->state != WIFISIM_CLIENT_MSG3_SENT) {
            s->refused++;
            return;
        }
        if (wpa_eapol_mic_check(c->ptk + WPA_KCK_OFFSET, frame, k.length)
            != 0) {
            s->mic_failures++;
            return;
        }
        c->state = WIFISIM_CLIENT_KEYED;
        c->deadline = 0;
        c->tx_pn = 0;
        c->rx_pn_set = false;
        s->handshakes++;
        return;
    }

    /* Group key message 2: Secure and MIC, Pairwise clear. */
    if (c->state != WIFISIM_CLIENT_REKEYING || !(info & EAPOL_INFO_SECURE)) {
        s->refused++;
        return;
    }
    if (wpa_eapol_mic_check(c->ptk + WPA_KCK_OFFSET, frame, k.length) != 0) {
        s->mic_failures++;
        return;
    }
    memcpy(s->gtk, c->next_gtk, sizeof s->gtk);
    s->gtk_index = c->next_gtk_index;
    s->gtk_pn = 0;
    c->state = WIFISIM_CLIENT_KEYED;
    c->deadline = 0;
    s->rekeys++;
}

bool wifisim_rekey(struct wifisim *s)
{
    struct wifisim_client *c = &s->client;

    if (c->state != WIFISIM_CLIENT_KEYED) {
        return false;
    }
    draw(s, c->next_gtk, sizeof c->next_gtk);
    c->next_gtk_index = s->gtk_index == 1 ? 2 : 1;
    c->tries = 0;
    send_group1(s);
    return true;
}

/* ---- The network behind the access point ----------------------------- */

/* The Internet checksum (RFC 1071): words added, carries folded back. */
static uint32_t sum_bytes(uint32_t sum, const uint8_t *p, unsigned n)
{
    unsigned i;

    for (i = 0; i + 1u < n; i += 2u) {
        sum += get_be16(p + i);
    }
    if (n & 1u) {
        sum += (uint32_t)p[n - 1u] << 8;
    }
    return sum;
}

static uint16_t fold(uint32_t sum)
{
    while (sum >> 16) {
        sum = (sum & 0xFFFFu) + (sum >> 16);
    }
    return (uint16_t)~sum;
}

/* The pseudo-header UDP and TCP sum over (RFC 768, RFC 9293 3.1). */
static uint32_t pseudo(uint32_t src, uint32_t dst, unsigned proto,
                       unsigned length)
{
    return (src >> 16) + (src & 0xFFFFu) + (dst >> 16) + (dst & 0xFFFFu)
         + proto + length;
}

/* `pkt` with the transport's `l4` bytes from offset 20, given its IPv4
 * header and sent from 10.77.0.1. */
static void ip_send(struct wifisim *s, const uint8_t *mac, uint32_t dst,
                    unsigned proto, uint8_t *pkt, unsigned l4)
{
    pkt[0] = 0x45;
    pkt[1] = 0;
    put_be16(pkt + 2, (uint16_t)(20u + l4));
    put_be16(pkt + 4, s->ip_id++);
    put_be16(pkt + 6, 0x4000);                    /* don't fragment */
    pkt[8] = 64;
    pkt[9] = (uint8_t)proto;
    put_be16(pkt + 10, 0);
    put_be32(pkt + 12, WIFISIM_ROUTER_IP);
    put_be32(pkt + 16, dst);
    put_be16(pkt + 10, fold(sum_bytes(0, pkt, 20)));

    deliver(s, mac, ROUTER, ETHERTYPE_IPV4, pkt, 20u + l4);
}

/* `pkt` with the datagram's `n` bytes from offset 28. */
static void udp_send(struct wifisim *s, const uint8_t *mac, uint32_t dst,
                     uint16_t sport, uint16_t dport, uint8_t *pkt, unsigned n)
{
    uint8_t *u = pkt + 20;
    uint16_t sum;

    put_be16(u, sport);
    put_be16(u + 2, dport);
    put_be16(u + 4, (uint16_t)(8u + n));
    put_be16(u + 6, 0);
    sum = fold(pseudo(WIFISIM_ROUTER_IP, dst, PROTO_UDP, 8u + n)
               + sum_bytes(0, u, 8u + n));
    put_be16(u + 6, sum == 0 ? 0xFFFFu : sum);   /* 0 means "none" */

    ip_send(s, mac, dst, PROTO_UDP, pkt, 8u + n);
}

/* ARP (RFC 826): a request for 10.77.0.1 answered with the router's
 * address, to whoever asked. */
static void arp(struct wifisim *s, const uint8_t *src, const uint8_t *p,
                unsigned n)
{
    uint8_t r[28];

    if (n < 28u || get_be16(p) != 1u || get_be16(p + 2) != ETHERTYPE_IPV4
        || p[4] != 6u || p[5] != 4u) {
        s->refused++;
        return;
    }
    if (get_be16(p + 6) != 1u || get_be32(p + 24) != WIFISIM_ROUTER_IP) {
        return;
    }

    put_be16(r, 1);
    put_be16(r + 2, ETHERTYPE_IPV4);
    r[4] = 6;
    r[5] = 4;
    put_be16(r + 6, 2);
    memcpy(r + 8, ROUTER, 6);
    put_be32(r + 14, WIFISIM_ROUTER_IP);
    memcpy(r + 18, p + 8, 6);
    memcpy(r + 24, p + 14, 4);

    deliver(s, src, ROUTER, ETHERTYPE_ARP, r, sizeof r);
}

/* An echo request answered with the same identifier, sequence and data
 * (RFC 792). */
static void icmp(struct wifisim *s, const uint8_t *mac, uint32_t src_ip,
                 const uint8_t *p, unsigned n)
{
    uint8_t pkt[PACKET_MAX];

    if (n < 8u || fold(sum_bytes(0, p, n)) != 0) {
        s->refused++;
        return;
    }
    if (p[0] != 8u || p[1] != 0 || 20u + n > sizeof pkt) {
        return;
    }

    memcpy(pkt + 20, p, n);
    pkt[20] = 0;                                  /* echo reply */
    put_be16(pkt + 22, 0);
    put_be16(pkt + 22, fold(sum_bytes(0, pkt + 20, n)));

    ip_send(s, mac, src_ip, PROTO_ICMP, pkt, n);
}

/* DHCP's message types (RFC 2132 9.6). */
#define DHCP_DISCOVER 1u
#define DHCP_OFFER    2u
#define DHCP_REQUEST  3u
#define DHCP_ACK      5u
#define DHCP_NAK      6u
#define DHCP_RELEASE  7u

#define DHCP_COOKIE   0x63825363u
#define DHCP_FIXED    236u          /* op to file, before the cookie */
#define DHCP_REPLY    300u          /* BOOTP's minimum, which some insist on */

/*
 * The DHCP server (RFC 2131): one address, 10.77.0.2, offered to a
 * DISCOVER and acknowledged to a REQUEST for it, with the netmask, the
 * router and the resolver at 10.77.0.1 and an hour's lease. A REQUEST for
 * any other address is refused with a NAK; one naming another server is
 * not ours to answer. The reply is broadcast when the client asked for
 * that or for a NAK, and otherwise sent to the address it is being given
 * (4.1).
 */
static void dhcp(struct wifisim *s, const uint8_t *d, unsigned n)
{
    uint8_t pkt[20 + 8 + DHCP_REPLY], *r = pkt + 28;
    uint8_t chaddr[6];
    unsigned at = DHCP_FIXED + 4u, type = 0, reply;
    uint32_t requested = 0, server = 0, ciaddr, to_ip;
    const uint8_t *to_mac;

    if (n < DHCP_FIXED + 4u || d[0] != 1u || d[1] != 1u || d[2] != 6u
        || get_be32(d + DHCP_FIXED) != DHCP_COOKIE) {
        s->refused++;
        return;
    }

    while (at < n) {
        unsigned code = d[at], length;
        const uint8_t *v;

        if (code == 0) {                          /* pad */
            at++;
            continue;
        }
        if (code == 255u) {                       /* end */
            break;
        }
        if (n - at < 2u || d[at + 1] > n - at - 2u) {
            s->refused++;
            return;
        }
        length = d[at + 1];
        v = d + at + 2;

        if (code == 53u && length == 1u) {
            type = v[0];
        } else if (code == 50u && length == 4u) {
            requested = get_be32(v);
        } else if (code == 54u && length == 4u) {
            server = get_be32(v);
        }
        at += 2u + length;
    }

    ciaddr = get_be32(d + 12);
    memcpy(chaddr, d + 28, 6);

    if (type == DHCP_DISCOVER) {
        reply = DHCP_OFFER;
    } else if (type == DHCP_REQUEST) {
        uint32_t want = requested != 0 ? requested : ciaddr;

        if (server != 0 && server != WIFISIM_ROUTER_IP) {
            return;
        }
        reply = want == WIFISIM_CLIENT_IP ? DHCP_ACK : DHCP_NAK;
    } else {
        if (type == DHCP_RELEASE) {
            s->leased = false;
        }
        return;
    }

    memset(r, 0, DHCP_REPLY);
    r[0] = 2;                                     /* BOOTREPLY */
    r[1] = 1;
    r[2] = 6;
    memcpy(r + 4, d + 4, 4);                      /* xid */
    memcpy(r + 10, d + 10, 2);                    /* flags */
    if (reply != DHCP_NAK) {
        put_be32(r + 16, WIFISIM_CLIENT_IP);      /* yiaddr */
    }
    memcpy(r + 28, chaddr, 6);
    put_be32(r + DHCP_FIXED, DHCP_COOKIE);

    at = DHCP_FIXED + 4u;
    r[at++] = 53; r[at++] = 1; r[at++] = (uint8_t)reply;
    r[at++] = 54; r[at++] = 4; put_be32(r + at, WIFISIM_ROUTER_IP); at += 4;
    if (reply != DHCP_NAK) {
        r[at++] = 51; r[at++] = 4; put_be32(r + at, WIFISIM_LEASE_SECONDS); at += 4;
        r[at++] = 1;  r[at++] = 4; put_be32(r + at, WIFISIM_NETMASK); at += 4;
        r[at++] = 3;  r[at++] = 4; put_be32(r + at, WIFISIM_ROUTER_IP); at += 4;
        r[at++] = 6;  r[at++] = 4; put_be32(r + at, WIFISIM_ROUTER_IP); at += 4;
    }
    r[at++] = 255;

    if (reply == DHCP_NAK || (get_be16(d + 10) & 0x8000u)) {
        to_ip = 0xFFFFFFFFu;
        to_mac = BROADCAST;
    } else if (ciaddr != 0) {
        to_ip = ciaddr;
        to_mac = chaddr;
    } else {
        to_ip = WIFISIM_CLIENT_IP;
        to_mac = chaddr;
    }

    udp_send(s, to_mac, to_ip, 67, 68, pkt, DHCP_REPLY);

    if (reply == DHCP_ACK) {
        s->leased = true;
    }
}

/*
 * The resolver (RFC 1035): one question, read label by label with every
 * length held to what is left and no compression in the question; an A
 * record for `kosmos.test`, an empty answer for its other types, and
 * NXDOMAIN for every other name. Authoritative, since `.test` is nobody
 * else's (RFC 6761).
 */
static void dns(struct wifisim *s, const uint8_t *mac, uint32_t src_ip,
                uint16_t sport, const uint8_t *d, unsigned n)
{
    static const char known[] = "kosmos.test";
    uint8_t pkt[PACKET_MAX], *r = pkt + 28;
    char name[256];
    unsigned at = 12, length = 0, qend, qtype, qclass, answers, out;
    uint16_t flags;
    bool found;

    if (n < 12u) {
        s->refused++;
        return;
    }
    flags = get_be16(d + 2);
    if ((flags & 0x8000u) || ((flags >> 11) & 0x0Fu) != 0
        || get_be16(d + 4) != 1u) {
        s->refused++;
        return;
    }

    for (;;) {
        unsigned label;

        if (at >= n) {
            s->refused++;
            return;
        }
        label = d[at];
        if (label == 0) {
            at++;
            break;
        }
        if ((label & 0xC0u) || n - at - 1u < label
            || length + label + 1u > 255u) {
            s->refused++;
            return;
        }
        if (length != 0) {
            name[length++] = '.';
        }
        for (unsigned i = 0; i < label; i++) {
            char ch = (char)d[at + 1u + i];

            name[length++] = (ch >= 'A' && ch <= 'Z') ? (char)(ch + 32) : ch;
        }
        at += 1u + label;
    }

    if (n - at < 4u) {
        s->refused++;
        return;
    }
    qtype = get_be16(d + at);
    qclass = get_be16(d + at + 2);
    qend = at + 4u;

    found = length == sizeof known - 1u && memcmp(name, known, length) == 0;
    answers = found && (qtype == 1u || qtype == 255u) && qclass == 1u;

    memcpy(r, d, 2);                              /* the id */
    put_be16(r + 2, (uint16_t)(0x8000u | 0x0400u | (flags & 0x0100u)
                               | 0x0080u | (found ? 0u : 3u)));
    put_be16(r + 4, 1);
    put_be16(r + 6, (uint16_t)answers);
    put_be16(r + 8, 0);
    put_be16(r + 10, 0);
    memcpy(r + 12, d + 12, qend - 12u);
    out = qend;

    if (answers) {
        r[out++] = 0xC0;                          /* the name, at 12 */
        r[out++] = 0x0C;
        put_be16(r + out, 1);       out += 2;     /* A */
        put_be16(r + out, 1);       out += 2;     /* IN */
        put_be32(r + out, 300);     out += 4;
        put_be16(r + out, 4);       out += 2;
        put_be32(r + out, WIFISIM_ROUTER_IP); out += 4;
    }

    udp_send(s, mac, src_ip, 53, sport, pkt, out);
}

/* ---- TCP, one connection at a time on port 80 ------------------------ */

static const char PAGE[] =
    "<html><head><title>Kosmos Wi-Fi</title></head>"
    "<body><p>Hello from Kosmos Wi-Fi</p></body></html>\n";
/* What the internet answers `signin.lua`: a network with no sign-in page. */
static const char ONLINE[] = "NetworkManager is online\n";
static const char NOT_FOUND[] = "<html><body><p>Not found</p></body></html>\n";
static const char BAD_REQUEST[] = "<html><body><p>Bad request</p></body></html>\n";

static void append(uint8_t *out, unsigned *n, unsigned room, const char *text,
                   unsigned length)
{
    if (length > room - *n) {
        length = room - *n;
    }
    memcpy(out + *n, text, length);
    *n += length;
}

static void append_str(uint8_t *out, unsigned *n, unsigned room,
                       const char *text)
{
    append(out, n, room, text, (unsigned)strlen(text));
}

/* The answer for `code`, an HTTP/1.0 response whole; a 200's body is `page`. */
static unsigned http_answer(int code, const char *page, uint8_t *out, unsigned room)
{
    const char *status, *body;
    char digits[12];
    unsigned n = 0, length, d = sizeof digits;

    switch (code) {
    case 200:
        status = "HTTP/1.0 200 OK\r\n";
        body = page;
        break;
    case 404:
        status = "HTTP/1.0 404 Not Found\r\n";
        body = NOT_FOUND;
        break;
    default:
        status = "HTTP/1.0 400 Bad Request\r\n";
        body = BAD_REQUEST;
        break;
    }

    length = (unsigned)strlen(body);
    do {
        digits[--d] = (char)('0' + length % 10u);
        length /= 10u;
    } while (length != 0 && d != 0);

    append_str(out, &n, room, status);
    append_str(out, &n, room, "Content-Type: text/html\r\nContent-Length: ");
    append(out, &n, room, digits + d, (unsigned)sizeof digits - d);
    append_str(out, &n, room, "\r\nConnection: close\r\n\r\n");
    append_str(out, &n, room, body);

    return n;
}

/* Sequence numbers compared round the circle (RFC 9293 3.4). */
static bool seq_after(uint32_t a, uint32_t b)
{
    return (int32_t)(a - b) > 0;
}

static void tcp_segment(struct wifisim *s, const uint8_t *mac, uint32_t dst,
                        uint16_t sport, uint16_t dport, uint32_t seq,
                        uint32_t ack, unsigned flags, const uint8_t *data,
                        unsigned n, bool mss)
{
    uint8_t pkt[PACKET_MAX], *t = pkt + 20;
    unsigned header = mss ? 24u : 20u;

    if (20u + header + n > sizeof pkt) {
        return;
    }

    put_be16(t, sport);
    put_be16(t + 2, dport);
    put_be32(t + 4, seq);
    put_be32(t + 8, ack);
    t[12] = (uint8_t)((header / 4u) << 4);
    t[13] = (uint8_t)flags;
    put_be16(t + 14, 8192);                       /* the window */
    put_be16(t + 16, 0);
    put_be16(t + 18, 0);
    if (mss) {
        t[20] = 2;                                /* MSS, 1460 */
        t[21] = 4;
        put_be16(t + 22, 1460);
    }
    if (n != 0) {
        memcpy(t + header, data, n);
    }
    put_be16(t + 16, fold(pseudo(WIFISIM_ROUTER_IP, dst, PROTO_TCP, header + n)
                          + sum_bytes(0, t, header + n)));

    ip_send(s, mac, dst, PROTO_TCP, pkt, header + n);
}

/* A reset for a segment nothing here takes (RFC 9293 3.10.7.1): the
 * acknowledgement it carried as our sequence, or else an acknowledgement
 * of everything it occupied. A reset is never answered with one. */
static void tcp_refuse(struct wifisim *s, const uint8_t *mac, uint32_t ip,
                       uint16_t port, uint16_t peer_port, uint32_t seq,
                       uint32_t ack, unsigned flags, unsigned n)
{
    if (flags & TCP_RST) {
        return;
    }
    if (flags & TCP_ACK) {
        tcp_segment(s, mac, ip, port, peer_port, ack, 0, TCP_RST, 0, 0, false);
    } else {
        uint32_t len = n + ((flags & TCP_SYN) ? 1u : 0u)
                         + ((flags & TCP_FIN) ? 1u : 0u);

        tcp_segment(s, mac, ip, port, peer_port, 0, seq + len,
                    TCP_RST | TCP_ACK, 0, 0, false);
    }
    s->tcp.resets++;
}

static void tcp_ack(struct wifisim *s)
{
    struct wifisim_tcp *t = &s->tcp;

    tcp_segment(s, t->peer_mac, t->peer_ip, WIFISIM_HTTP_PORT, t->peer_port,
                t->snd_nxt, t->rcv_nxt, TCP_ACK, 0, 0, false);
}

static void tcp_syn_ack(struct wifisim *s)
{
    struct wifisim_tcp *t = &s->tcp;

    tcp_segment(s, t->peer_mac, t->peer_ip, WIFISIM_HTTP_PORT, t->peer_port,
                t->iss, t->rcv_nxt, TCP_SYN | TCP_ACK, 0, 0, true);
}

/* The answer from the first byte not yet acknowledged, with our FIN after
 * it: the page and the FIN are one segment, as a short reply can be. */
static void tcp_send_answer(struct wifisim *s)
{
    struct wifisim_tcp *t = &s->tcp;
    uint8_t answer[512];
    unsigned n = http_answer(t->answer, t->page, answer, sizeof answer);
    unsigned from = t->snd_una - (t->iss + 1u);

    if (from > n) {
        from = n;                                 /* only the FIN is left */
    }
    tcp_segment(s, t->peer_mac, t->peer_ip, WIFISIM_HTTP_PORT, t->peer_port,
                t->snd_una, t->rcv_nxt, TCP_ACK | TCP_PSH | TCP_FIN,
                answer + from, n - from, false);
}

/* The request so far ends its headers: a blank line. */
static bool request_whole(const struct wifisim_tcp *t)
{
    for (unsigned i = 0; i + 1u < t->request_length; i++) {
        if (t->request[i] == '\n'
            && (t->request[i + 1u] == '\n'
                || (t->request[i + 1u] == '\r' && i + 2u < t->request_length
                    && t->request[i + 2u] == '\n'))) {
            return true;
        }
    }
    return false;
}

static bool starts(const struct wifisim_tcp *t, const char *text)
{
    unsigned n = (unsigned)strlen(text);

    return t->request_length >= n && memcmp(t->request, text, n) == 0;
}

#define ONLINE_GET "GET /check_network_status.txt "

static int choose_answer(const struct wifisim_tcp *t)
{
    if (!request_whole(t) || !starts(t, "GET ")) {
        return 400;
    }
    if (starts(t, "GET / ") || starts(t, "GET /index.html ") || starts(t, ONLINE_GET)) {
        return 200;
    }
    return 404;
}

static void tcp_close(struct wifisim *s)
{
    struct wifisim_tcp *t = &s->tcp;
    unsigned served = t->served, resets = t->resets;

    memset(t, 0, sizeof *t);
    t->state = WIFISIM_TCP_LISTEN;
    t->served = served;
    t->resets = resets;
}

/*
 * A segment to port 80. LISTEN takes a SYN; a SYN from anyone else while
 * a connection is open is refused with a reset, since one at a time is
 * what this serves. In a connection, a segment that is not the next one
 * expected is answered with an acknowledgement of where we are and
 * dropped (3.10.7.4); the next one moves the acknowledgement, adds to the
 * request, and once the request is whole - or the peer has finished
 * sending - the answer goes with our FIN. The connection is over when
 * both FINs are acknowledged.
 */
static void tcp(struct wifisim *s, const uint8_t *mac, uint32_t src_ip,
                const uint8_t *p, unsigned n, uint32_t dst_ip)
{
    struct wifisim_tcp *t = &s->tcp;
    unsigned header, flags, length;
    uint16_t sport, dport;
    uint32_t seq, ack;
    const uint8_t *data;
    bool ours;

    if (n < 20u) {
        s->refused++;
        return;
    }
    header = (unsigned)(p[12] >> 4) * 4u;
    if (header < 20u || header > n
        || fold(pseudo(src_ip, dst_ip, PROTO_TCP, n) + sum_bytes(0, p, n)) != 0) {
        s->refused++;
        return;
    }
    if (dst_ip != WIFISIM_ROUTER_IP) {
        return;
    }

    sport = get_be16(p);
    dport = get_be16(p + 2);
    seq = get_be32(p + 4);
    ack = get_be32(p + 8);
    flags = p[13];
    data = p + header;
    length = n - header;

    ours = t->state != WIFISIM_TCP_LISTEN && t->peer_ip == src_ip
        && t->peer_port == sport;

    if (dport != WIFISIM_HTTP_PORT || (!ours && t->state != WIFISIM_TCP_LISTEN)) {
        tcp_refuse(s, mac, src_ip, dport, sport, seq, ack, flags, length);
        return;
    }

    if (!ours) {
        if ((flags & (TCP_RST | TCP_ACK)) || !(flags & TCP_SYN)) {
            tcp_refuse(s, mac, src_ip, dport, sport, seq, ack, flags, length);
            return;
        }
        memcpy(t->peer_mac, mac, 6);
        t->peer_ip = src_ip;
        t->peer_port = sport;
        draw(s, (uint8_t *)&t->iss, sizeof t->iss);
        t->rcv_nxt = seq + 1u;
        t->snd_una = t->iss;
        t->snd_nxt = t->iss + 1u;
        t->state = WIFISIM_TCP_SYN_RECEIVED;
        t->tries = 1;
        t->deadline = s->now + WIFISIM_TCP_MS;
        tcp_syn_ack(s);
        return;
    }

    if (flags & TCP_RST) {
        if (seq == t->rcv_nxt) {
            tcp_close(s);
        }
        return;
    }

    if (flags & TCP_SYN) {
        if (t->state == WIFISIM_TCP_SYN_RECEIVED && seq + 1u == t->rcv_nxt) {
            tcp_syn_ack(s);                       /* our SYN-ACK was lost */
        } else {
            tcp_ack(s);                           /* a challenge (RFC 5961) */
        }
        return;
    }

    if (seq != t->rcv_nxt) {
        if (length != 0 || (flags & TCP_FIN)) {
            tcp_ack(s);
        }
        return;
    }
    if (!(flags & TCP_ACK)) {
        return;
    }
    if (seq_after(ack, t->snd_nxt)) {
        tcp_ack(s);                               /* acknowledges the future */
        return;
    }
    if (seq_after(ack, t->snd_una)) {
        t->snd_una = ack;
    }

    if (t->state == WIFISIM_TCP_SYN_RECEIVED) {
        if (t->snd_una != t->snd_nxt) {
            tcp_refuse(s, mac, src_ip, dport, sport, seq, ack, flags, length);
            tcp_close(s);
            return;
        }
        t->state = WIFISIM_TCP_ESTABLISHED;
        t->tries = 0;
        t->deadline = s->now + WIFISIM_TCP_MS;    /* how long to wait for it */
    }

    if (length != 0) {
        if (t->state == WIFISIM_TCP_ESTABLISHED) {
            unsigned room = sizeof t->request - t->request_length;

            append((uint8_t *)t->request, &t->request_length,
                   sizeof t->request, (const char *)data,
                   length < room ? length : room);
        }
        t->rcv_nxt += length;
    }
    if (flags & TCP_FIN) {
        t->rcv_nxt += 1u;
        t->peer_fin = true;
    }

    if (t->state == WIFISIM_TCP_ESTABLISHED
        && (request_whole(t) || t->peer_fin
            || t->request_length == sizeof t->request)) {
        uint8_t answer[512];

        t->answer = choose_answer(t);
        t->page = starts(t, ONLINE_GET) ? ONLINE : PAGE;
        t->state = WIFISIM_TCP_ANSWERED;
        t->snd_nxt = t->iss + 1u
                   + http_answer(t->answer, t->page, answer, sizeof answer) + 1u;
        t->tries = 1;
        t->deadline = s->now + WIFISIM_TCP_MS;
        tcp_send_answer(s);
    } else if (length != 0 || (flags & TCP_FIN)) {
        tcp_ack(s);
    }

    if (t->state == WIFISIM_TCP_ANSWERED && t->snd_una == t->snd_nxt) {
        t->deadline = 0;
        if (t->peer_fin) {
            t->served++;
            tcp_close(s);
        }
    }
}

static void tcp_timer(struct wifisim *s)
{
    struct wifisim_tcp *t = &s->tcp;

    if (t->deadline == 0 || s->now < t->deadline) {
        return;
    }

    if (t->tries >= WIFISIM_TCP_TRIES) {
        tcp_segment(s, t->peer_mac, t->peer_ip, WIFISIM_HTTP_PORT,
                    t->peer_port, t->snd_nxt, 0, TCP_RST, 0, 0, false);
        t->resets++;
        tcp_close(s);
        return;
    }

    t->tries++;
    t->deadline = s->now + WIFISIM_TCP_MS;

    if (t->state == WIFISIM_TCP_SYN_RECEIVED) {
        tcp_syn_ack(s);
    } else if (t->state == WIFISIM_TCP_ANSWERED) {
        tcp_send_answer(s);
    }
    /* ESTABLISHED: waiting for a request, which only the peer can send. */
}

/* ---- IPv4 ------------------------------------------------------------- */

static void ipv4(struct wifisim *s, const uint8_t *mac, const uint8_t *p,
                 unsigned n)
{
    unsigned header, total, l4n;
    uint32_t src_ip, dst_ip;
    const uint8_t *l4;

    if (n < 20u || (p[0] >> 4) != 4u) {
        s->refused++;
        return;
    }
    header = (unsigned)(p[0] & 0x0Fu) * 4u;
    total = get_be16(p + 2);
    if (header < 20u || header > n || total < header || total > n
        || fold(sum_bytes(0, p, header)) != 0) {
        s->refused++;
        return;
    }
    if (get_be16(p + 6) & 0x3FFFu) {              /* a fragment: not here */
        s->refused++;
        return;
    }

    src_ip = get_be32(p + 12);
    dst_ip = get_be32(p + 16);
    if (dst_ip != WIFISIM_ROUTER_IP && dst_ip != 0xFFFFFFFFu
        && dst_ip != LAN_BROADCAST_IP) {
        return;                                   /* nothing else is here */
    }

    l4 = p + header;
    l4n = total - header;

    switch (p[9]) {
    case PROTO_ICMP:
        if (dst_ip == WIFISIM_ROUTER_IP) {
            icmp(s, mac, src_ip, l4, l4n);
        }
        return;

    case PROTO_TCP:
        tcp(s, mac, src_ip, l4, l4n, dst_ip);
        return;

    case PROTO_UDP: {
        unsigned length;
        uint16_t sport, dport;

        if (l4n < 8u) {
            s->refused++;
            return;
        }
        length = get_be16(l4 + 4);
        if (length < 8u || length > l4n
            || (get_be16(l4 + 6) != 0
                && fold(pseudo(src_ip, dst_ip, PROTO_UDP, length)
                        + sum_bytes(0, l4, length)) != 0)) {
            s->refused++;
            return;
        }
        sport = get_be16(l4);
        dport = get_be16(l4 + 2);

        if (dport == 67u && sport == 68u) {
            dhcp(s, l4 + 8, length - 8u);
        } else if (dport == 53u && dst_ip == WIFISIM_ROUTER_IP) {
            dns(s, mac, src_ip, sport, l4 + 8, length - 8u);
        }
        return;
    }

    default:
        return;
    }
}

/* An Ethernet frame from the station into the network: for the router,
 * or for everyone. */
static void network(struct wifisim *s, const uint8_t *src, const uint8_t *dst,
                    uint16_t ethertype, const uint8_t *p, unsigned n)
{
    if (!same_addr(dst, ROUTER) && !group_addr(dst)) {
        return;
    }
    if (ethertype == ETHERTYPE_ARP) {
        arp(s, src, p, n);
    } else if (ethertype == ETHERTYPE_IPV4) {
        ipv4(s, src, p, n);
    }
}

/* ---- The access point hearing the station ---------------------------- */

/* The BSS with this BSSID on the tuned channel, or -1. */
static int bss_at(const struct wifisim *s, const uint8_t *bssid)
{
    for (unsigned i = 0; i < WIFISIM_BSS_COUNT; i++) {
        if (s->bss[i].channel == s->channel
            && same_addr(bssid, s->bss[i].bssid)) {
            return (int)i;
        }
    }
    return -1;
}

/* Elements one after another, each whole within `n`. */
static bool elements_whole(const uint8_t *p, unsigned n)
{
    unsigned at = 0;

    while (at < n) {
        if (n - at < 2u || p[at + 1] > n - at - 2u) {
            return false;
        }
        at += 2u + p[at + 1];
    }
    return true;
}

/* The first element `id`, its contents and length, among elements already
 * known to be whole; 0 when there is none. */
static const uint8_t *element(const uint8_t *p, unsigned n, unsigned id,
                              unsigned *length)
{
    unsigned at = 0;

    while (at < n) {
        if (p[at] == id) {
            *length = p[at + 1];
            return p + at + 2;
        }
        at += 2u + p[at + 1];
    }
    return 0;
}

/* A probe request (9.3.3.9): every BSS on this channel answers one to
 * everyone; a BSS answers one by name or by BSSID when it is that one. */
static void probe(struct wifisim *s, const uint8_t *f, unsigned length,
                  const struct ieee80211_hdr *h)
{
    const uint8_t *body = f + h->length, *ssid;
    unsigned n = length - h->length, ssid_length = 0;

    if (!elements_whole(body, n)
        || (ssid = element(body, n, IEEE80211_EID_SSID, &ssid_length)) == 0
        || ssid_length > IEEE80211_SSID_MAX) {
        s->refused++;
        return;
    }

    for (unsigned i = 0; i < WIFISIM_BSS_COUNT; i++) {
        const struct wifisim_bss *b = &s->bss[i];

        if (b->channel != s->channel
            || (!group_addr(h->addr1) && !same_addr(h->addr1, b->bssid))
            || (!group_addr(h->addr3) && !same_addr(h->addr3, b->bssid))) {
            continue;
        }
        if (ssid_length != 0
            && (ssid_length != b->ssid_length
                || memcmp(ssid, b->ssid, ssid_length) != 0)) {
            continue;
        }
        announce(s, b, IEEE80211_PROBE_RESP, h->addr2);
    }
}

/* Open System authentication (12.3.3.2): transaction 1 answered with 2,
 * success, and the station is the one this access point now knows; any
 * other algorithm is answered with status 13. */
static void authenticate(struct wifisim *s, const uint8_t *f, unsigned length,
                         int b)
{
    struct ieee80211_auth a;
    uint16_t status;
    uint8_t *r = s->tx;
    unsigned n;

    if (ieee80211_parse_auth(f, length, &a) != IEEE80211_OK) {
        s->refused++;
        return;
    }
    if (a.transaction != 1u) {
        return;
    }
    status = a.algorithm == IEEE80211_AUTH_OPEN ? IEEE80211_STATUS_SUCCESS
                                                : STATUS_NOT_SUPPORTED_ALG;

    n = mgmt_header(s, r, IEEE80211_AUTH, a.from, &s->bss[b]);
    put_le16(r + n, a.algorithm);
    put_le16(r + n + 2, 2);
    put_le16(r + n + 4, status);
    heard(s, r, n + 6u, s->bss[b].rssi, s->bss[b].channel);

    if (status == IEEE80211_STATUS_SUCCESS) {
        forget(s);
        s->client.state = WIFISIM_CLIENT_AUTHENTICATED;
        s->client.bss = (unsigned)b;
        memcpy(s->client.addr, a.from, 6);
    }
}

/*
 * An association or reassociation request (9.3.3.5, 9.3.3.7): the SSID
 * must be this BSS's, and on `Kosmos WPA2` the station's RSN element must
 * ask for what the network offers - CCMP both ways and PSK - or the
 * status says which part it got wrong. On success an AID, and on a
 * secured network message 1 right behind the response.
 */
static void associate(struct wifisim *s, const uint8_t *f, unsigned length,
                      const struct ieee80211_hdr *h, int b)
{
    struct wifisim_client *c = &s->client;
    const struct wifisim_bss *bss = &s->bss[b];
    unsigned fixed = h->subtype == REASSOC_REQ ? 10u : 4u;
    const uint8_t *body = f + h->length, *ssid, *rsn = 0;
    unsigned n = length - h->length, ssid_length = 0, rsn_length = 0;
    uint16_t status = IEEE80211_STATUS_SUCCESS;
    uint8_t *r = s->tx;
    unsigned at;

    if (c->state == WIFISIM_CLIENT_NONE || !same_addr(c->addr, h->addr2)
        || c->bss != (unsigned)b) {
        send_deauth(s, bss, h->addr2, REASON_CLASS2_NOT_AUTH);
        return;
    }
    if (n < fixed || !elements_whole(body + fixed, n - fixed)) {
        s->refused++;
        return;
    }
    body += fixed;
    n -= fixed;

    ssid = element(body, n, IEEE80211_EID_SSID, &ssid_length);
    if (ssid == 0 || ssid_length != bss->ssid_length
        || memcmp(ssid, bss->ssid, ssid_length) != 0) {
        status = STATUS_UNSPECIFIED;
    } else if (bss->secured) {
        struct ieee80211_rsn want;

        rsn = element(body, n, IEEE80211_EID_RSN, &rsn_length);
        if (rsn == 0 || ieee80211_parse_rsn(rsn, rsn_length, &want)
                        != IEEE80211_OK) {
            status = STATUS_INVALID_ELEMENT;
        } else if (want.group != IEEE80211_CIPHER_CCMP) {
            status = STATUS_INVALID_GROUP;
        } else if (want.pairwise_count != 1u
                   || want.pairwise[0] != IEEE80211_CIPHER_CCMP) {
            status = STATUS_INVALID_PAIRWISE;
        } else if (want.akm_count != 1u
                   || want.akm[0] != IEEE80211_AKM_PSK) {
            status = STATUS_INVALID_AKMP;
        }
    }

    at = mgmt_header(s, r, h->subtype == REASSOC_REQ ? REASSOC_RESP
                                                     : IEEE80211_ASSOC_RESP,
                     h->addr2, bss);
    put_le16(r + at, (uint16_t)(IEEE80211_CAP_ESS | IEEE80211_CAP_SHORT_SLOT
                                | (bss->secured ? IEEE80211_CAP_PRIVACY : 0)));
    put_le16(r + at + 2, status);
    put_le16(r + at + 4, status == IEEE80211_STATUS_SUCCESS ? 0xC001u : 0);
    at += 6;
    r[at++] = IEEE80211_EID_RATES;
    r[at++] = sizeof RATES;
    memcpy(r + at, RATES, sizeof RATES);
    at += sizeof RATES;
    heard(s, r, at, bss->rssi, bss->channel);

    if (status != IEEE80211_STATUS_SUCCESS) {
        c->state = WIFISIM_CLIENT_AUTHENTICATED;
        return;
    }

    c->aid = 1;
    c->replay = 0;
    c->state = WIFISIM_CLIENT_ASSOCIATED;
    if (!bss->secured) {
        return;
    }

    /* The element whole, ID and length too, as message 2 must repeat it. */
    c->rsn_length = rsn_length + 2u;
    memcpy(c->rsn, rsn - 2, c->rsn_length);
    draw(s, c->anonce, sizeof c->anonce);
    c->tries = 0;
    send_msg1(s);
}

static void ap_mgmt(struct wifisim *s, const uint8_t *f, unsigned length,
                    const struct ieee80211_hdr *h)
{
    int b;

    if (h->subtype == IEEE80211_PROBE_REQ) {
        probe(s, f, length, h);
        return;
    }

    b = bss_at(s, h->addr1);
    if (b < 0) {
        return;                                   /* to some other BSS */
    }

    switch (h->subtype) {
    case IEEE80211_AUTH:
        authenticate(s, f, length, b);
        return;

    case IEEE80211_ASSOC_REQ:
    case REASSOC_REQ:
        associate(s, f, length, h, b);
        return;

    case IEEE80211_DEAUTH:
    case IEEE80211_DISASSOC: {
        struct ieee80211_leave l;

        if (ieee80211_parse_leave(f, length, &l) != IEEE80211_OK) {
            s->refused++;
            return;
        }
        if (s->client.state != WIFISIM_CLIENT_NONE
            && same_addr(l.from, s->client.addr)
            && s->client.bss == (unsigned)b) {
            forget(s);
        }
        return;
    }

    default:
        return;
    }
}

/*
 * A data frame to the distribution system. Before the four-way handshake
 * a secured BSS takes only EAPOL, in the clear; after it, only frames
 * protected under the PTK with a packet number newer than the last. A
 * frame from a station that is not associated is answered with a
 * deauthentication, reason 7, as an access point does.
 */
static void ap_data(struct wifisim *s, const uint8_t *f, unsigned length,
                    const struct ieee80211_hdr *h)
{
    struct wifisim_client *c = &s->client;
    const uint8_t *body;
    unsigned n;
    uint16_t ethertype;
    int b = bss_at(s, h->addr1);

    if (b < 0) {
        return;
    }
    if ((h->flags & (IEEE80211_FC_TO_DS | IEEE80211_FC_FROM_DS))
        != IEEE80211_FC_TO_DS) {
        s->refused++;
        return;
    }
    if (!associated(c) || !same_addr(h->addr2, c->addr)
        || c->bss != (unsigned)b) {
        send_deauth(s, &s->bss[b], h->addr2, REASON_CLASS3_NOT_ASSOC);
        return;
    }
    if (h->subtype & 0x04u) {
        return;                                   /* no data: a null frame */
    }
    if ((h->flags & IEEE80211_FC_MORE_FRAG) || h->fragment != 0
        || (h->qos && (h->qos_control & 0x0080u))) {
        s->refused++;                             /* fragments, A-MSDUs */
        return;
    }

    if (h->flags & IEEE80211_FC_PROTECTED) {
        uint64_t pn;
        long r;

        if (!keyed(c)) {
            s->refused++;
            return;
        }
        /* Opened where it can be written: `s->rx`, where a frame this
         * radio sealed already is. */
        if (f != s->rx) {
            memcpy(s->rx, f, length);
        }
        r = wpa_ccmp_open(c->ptk + WPA_TK_OFFSET, s->rx, length, &pn);
        if (r < 0) {
            s->ccmp_failures++;
            return;
        }
        if (c->rx_pn_set && pn <= c->rx_pn) {
            s->replays++;
            return;
        }
        c->rx_pn = pn;
        c->rx_pn_set = true;
        s->opened++;
        body = s->rx + h->length + 8u;
        n = (unsigned)r;
    } else {
        if (keyed(c)) {
            s->refused++;
            return;
        }
        body = f + h->length;
        n = length - h->length;
    }

    if (n < 8u || memcmp(body, SNAP, 6) != 0) {
        s->refused++;
        return;
    }
    ethertype = get_be16(body + 6);

    if (ethertype == IEEE80211_ETHERTYPE_EAPOL) {
        if (s->bss[b].secured) {
            authenticator(s, body + 8, n - 8u);
        }
        return;
    }
    if (s->bss[b].secured && !keyed(c)) {
        s->refused++;
        return;
    }
    network(s, h->addr2, h->addr3, ethertype, body + 8, n - 8u);
}

/*
 * What the station sends. A frame that needs no sealing is heard where the
 * caller has it, so every reader behind the access point reads the
 * caller's bytes and no further - which is what lets a test end a frame
 * on an unmapped page and see that nothing reads past it. A sealed one is
 * built in `s->rx`.
 */
int wifisim_send(struct wifisim *s, const uint8_t *frame, unsigned length)
{
    struct ieee80211_hdr h;
    const uint8_t *f = frame;
    unsigned n = length;

    if (length > WIFISIM_FRAME_MAX
        || ieee80211_parse_header(frame, length, &h) != IEEE80211_OK) {
        return WIFISIM_EFRAME;
    }

    if (h.type == IEEE80211_TYPE_DATA && !(h.flags & IEEE80211_FC_PROTECTED)
        && s->pairwise.set) {
        unsigned data = length - h.length;
        long r;

        if (length + 16u > WIFISIM_FRAME_MAX
            || wpa_80211_header_bytes(frame) != h.length) {
            return WIFISIM_EFRAME;
        }
        memcpy(s->rx, frame, h.length);
        memcpy(s->rx + h.length + 8u, frame + h.length, data);
        r = wpa_ccmp_seal(s->pairwise.key, s->rx, data, ++s->tx_pn, 0);
        if (r < 0) {
            return WIFISIM_EFRAME;
        }
        f = s->rx;
        n = (unsigned)r;
        s->sealed++;

        /* `h` described the frame before it was sealed. */
        if (ieee80211_parse_header(f, n, &h) != IEEE80211_OK) {
            return WIFISIM_EFRAME;
        }
    }

    memcpy(s->air, f, n);
    s->air_length = n;

    if (h.type == IEEE80211_TYPE_MGMT) {
        ap_mgmt(s, f, n, &h);
    } else if (h.type == IEEE80211_TYPE_DATA) {
        ap_data(s, f, n, &h);
    }

    return WIFISIM_OK;
}

/* ---- The radio's side ------------------------------------------------- */

/* A protected frame opened in place under the key it names, its CCMP
 * header taken out and its Protected bit cleared; the length left, or 0
 * when it is dropped. */
static unsigned open_heard(struct wifisim *s, uint8_t *f, unsigned n)
{
    size_t header = wpa_80211_header_bytes(f);
    struct wifisim_key *k;
    uint64_t pn;
    long d;

    if (n < header + 16u) {
        s->refused++;
        return 0;
    }
    k = group_addr(f + 4) ? &s->group[f[header + 3] >> 6] : &s->pairwise;
    if (!k->set) {
        s->refused++;
        return 0;
    }

    d = wpa_ccmp_open(k->key, f, n, &pn);
    if (d < 0) {
        s->ccmp_failures++;
        return 0;
    }
    if (k->rx_pn_set && pn <= k->rx_pn) {
        s->replays++;
        return 0;
    }
    k->rx_pn = pn;
    k->rx_pn_set = true;
    s->opened++;
    s->taken_sealed = true;
    s->taken_pn = pn;
    s->taken_key_id = (uint8_t)(f[header + 3] >> 6);

    memmove(f + header, f + header + 8u, (size_t)d);
    f[1] &= (uint8_t)~IEEE80211_FC_PROTECTED;

    return (unsigned)(header + (size_t)d);
}

unsigned wifisim_take(struct wifisim *s, uint8_t *out, unsigned room,
                      int *rssi)
{
    while (s->count != 0) {
        unsigned at = s->head, n = s->length[at];
        uint8_t *f = s->queue[at];

        s->head = (s->head + 1u) % WIFISIM_QUEUE;
        s->count--;
        s->taken_sealed = false;

        if (s->on[at] != s->channel || n < IEEE80211_MGMT_HDR) {
            continue;
        }
        if (!group_addr(f + 4) && !same_addr(f + 4, s->radio)) {
            continue;
        }
        if (f[1] & IEEE80211_FC_PROTECTED) {
            n = open_heard(s, f, n);
            if (n == 0) {
                continue;
            }
        }
        if (room < n) {
            s->dropped++;
            continue;
        }

        memcpy(out, f, n);
        *rssi = s->rssi[at];
        return n;
    }

    return 0;
}

bool wifisim_install_pairwise(struct wifisim *s, const uint8_t tk[16])
{
    memset(&s->pairwise, 0, sizeof s->pairwise);
    memcpy(s->pairwise.key, tk, 16);
    s->pairwise.set = true;
    s->tx_pn = 0;
    return true;
}

bool wifisim_install_group(struct wifisim *s, unsigned index,
                           const uint8_t *key, unsigned length,
                           const uint8_t rsc[8])
{
    struct wifisim_key *k;

    if (index > 3u || length != 16u) {
        return false;
    }
    k = &s->group[index];
    memset(k, 0, sizeof *k);
    memcpy(k->key, key, 16);
    k->set = true;

    /* The RSC is the last packet number sent under the key (12.7.2), the
     * low 48 bits little-endian: every frame heard must be newer. */
    if (rsc != 0) {
        k->rx_pn = get_le64(rsc) & 0xFFFFFFFFFFFFull;
    }
    k->rx_pn_set = true;
    return true;
}

void wifisim_clear_keys(struct wifisim *s)
{
    memset(&s->pairwise, 0, sizeof s->pairwise);
    memset(s->group, 0, sizeof s->group);
    s->tx_pn = 0;
}

/* ---- Time ------------------------------------------------------------- */

void wifisim_tick(struct wifisim *s, uint64_t now)
{
    struct wifisim_client *c = &s->client;

    s->now = now;

    if (s->channel != 0 && now >= s->next_beacon) {
        for (unsigned i = 0; i < WIFISIM_BSS_COUNT; i++) {
            if (s->bss[i].channel == s->channel) {
                announce(s, &s->bss[i], IEEE80211_BEACON, BROADCAST);
            }
        }
        s->next_beacon = now + WIFISIM_BEACON_MS;
    }

    /* A handshake message not answered: sent again until the tries are
     * spent, then the station is sent away - 15 for the four-way
     * handshake, 16 for the group key's. */
    if (c->deadline != 0 && now >= c->deadline) {
        const struct wifisim_bss *b = &s->bss[c->bss];

        c->deadline = 0;
        switch (c->state) {
        case WIFISIM_CLIENT_MSG1_SENT:
        case WIFISIM_CLIENT_MSG3_SENT:
            if (c->tries < WIFISIM_EAPOL_TRIES) {
                if (c->state == WIFISIM_CLIENT_MSG1_SENT) {
                    send_msg1(s);
                } else {
                    send_msg3(s);
                }
            } else {
                send_deauth(s, b, c->addr, IEEE80211_REASON_4WAY_TIMEOUT);
                forget(s);
            }
            break;

        case WIFISIM_CLIENT_REKEYING:
            if (c->tries < WIFISIM_EAPOL_TRIES) {
                send_group1(s);
            } else {
                send_deauth(s, b, c->addr, IEEE80211_REASON_GROUP_TIMEOUT);
                forget(s);
            }
            break;

        default:
            break;
        }
    }

    tcp_timer(s);
}
