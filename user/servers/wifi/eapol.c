/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * EAPOL-Key frames and the supplicant's handshakes. `eapol.h` says what and
 * why; the section numbers are IEEE Std 802.11-2020's. EAPOL's fields are
 * big-endian (12.7.2), unlike 802.11's own.
 */

#include "eapol.h"

#include <string.h>

/* `user/include/bytes.h`, by its path from here: the host test compiles this
 * file with no include path for it. */
#include "../../include/bytes.h"

#include "ieee80211.h"

static uint64_t get_be64(const uint8_t *p)
{
    return (uint64_t)get_be32(p) << 32 | get_be32(p + 4);
}

static void put_be64(uint8_t *p, uint64_t v)
{
    put_be32(p, (uint32_t)(v >> 32));
    put_be32(p + 4, (uint32_t)v);
}

/* Compared in time that does not depend on where they differ, as a MIC
 * check should be. */
static bool same(const uint8_t *a, const uint8_t *b, unsigned n)
{
    uint8_t d = 0;

    for (unsigned i = 0; i < n; i++) {
        d |= (uint8_t)(a[i] ^ b[i]);
    }
    return d == 0;
}

int eapol_parse_key(const uint8_t *frame, unsigned length,
                    struct eapol_key *out)
{
    const uint8_t *b;

    memset(out, 0, sizeof *out);

    if (length < EAPOL_HEADER) {
        return EAPOL_ESHORT;
    }

    out->version = frame[0];
    out->body_length = get_be16(frame + 2);

    /* Versions 1 to 3 of 802.1X all carry the same EAPOL-Key frame. */
    if (out->version == 0 || out->version > 3u) {
        return EAPOL_EMALFORMED;
    }
    if (frame[1] != EAPOL_TYPE_KEY) {
        return EAPOL_ETYPE;
    }
    if (out->body_length > length - EAPOL_HEADER) {
        return EAPOL_ESHORT;
    }
    if (out->body_length < EAPOL_KEY_FIXED) {
        return EAPOL_EMALFORMED;
    }

    b = frame + EAPOL_HEADER;
    out->descriptor = b[0];
    if (out->descriptor != EAPOL_DESCRIPTOR_RSN) {
        return EAPOL_ETYPE;
    }

    out->info = get_be16(b + 1);
    out->key_length = get_be16(b + 3);
    out->replay = get_be64(b + 5);
    memcpy(out->nonce, b + 13, EAPOL_NONCE);
    memcpy(out->iv, b + 45, 16);
    memcpy(out->rsc, b + 61, 8);
    memcpy(out->mic, b + 77, EAPOL_MIC);
    out->data_length = get_be16(b + 93);

    if (out->data_length > out->body_length - EAPOL_KEY_FIXED) {
        return EAPOL_EMALFORMED;
    }

    out->data = b + EAPOL_KEY_FIXED;
    out->length = EAPOL_HEADER + out->body_length;

    return EAPOL_OK;
}

unsigned eapol_build_key(uint8_t *out, unsigned room, uint16_t info,
                         uint16_t key_length, uint64_t replay,
                         const uint8_t nonce[EAPOL_NONCE],
                         const uint8_t rsc[8],
                         const uint8_t *data, unsigned data_length)
{
    unsigned total = EAPOL_HEADER + EAPOL_KEY_FIXED + data_length;
    uint8_t *b = out + EAPOL_HEADER;

    if (data_length > 0xFFFFu - EAPOL_KEY_FIXED || room < total) {
        return 0;
    }

    memset(out, 0, EAPOL_HEADER + EAPOL_KEY_FIXED);

    /* 802.1X-2004's version 2, which every access point takes. */
    out[0] = 2;
    out[1] = EAPOL_TYPE_KEY;
    put_be16(out + 2, (uint16_t)(EAPOL_KEY_FIXED + data_length));

    b[0] = EAPOL_DESCRIPTOR_RSN;
    put_be16(b + 1, info);
    put_be16(b + 3, key_length);
    put_be64(b + 5, replay);
    if (nonce != 0) {
        memcpy(b + 13, nonce, EAPOL_NONCE);
    }
    if (rsc != 0) {
        memcpy(b + 61, rsc, 8);
    }
    put_be16(b + 93, (uint16_t)data_length);
    if (data_length != 0) {
        memcpy(b + EAPOL_KEY_FIXED, data, data_length);
    }

    return total;
}

/*
 * Elements and KDEs one after another, each an ID, a length and that many
 * bytes; a KDE is ID 0xDD with the OUI 00-0F-AC and a data type. 0xDD
 * with a length of 0, or alone at the end, is where padding begins
 * (12.7.2): no KDE is that short.
 */
int eapol_parse_kdes(const uint8_t *data, unsigned length,
                     struct eapol_kdes *out)
{
    unsigned at = 0;

    memset(out, 0, sizeof *out);

    while (at < length) {
        unsigned id = data[at], n;
        const uint8_t *e;

        if (id == IEEE80211_EID_VENDOR
            && (length - at < 2u || data[at + 1] == 0)) {
            break;
        }
        if (length - at < 2u) {
            return EAPOL_EMALFORMED;
        }
        n = data[at + 1];
        if (n > length - at - 2u) {
            return EAPOL_EMALFORMED;
        }
        e = data + at + 2;

        if (id == IEEE80211_EID_RSN && out->rsn == 0) {
            out->rsn = data + at;
            out->rsn_length = n + 2u;
        } else if (id == IEEE80211_EID_VENDOR && n >= 4u
                   && e[0] == 0x00 && e[1] == 0x0F && e[2] == 0xAC
                   && e[3] == 1u && !out->gtk) {
            /* GTK KDE (12.7.2, figure 12-36): Key ID in bits 1:0 and Tx in
             * bit 2 of the first byte, a reserved byte, then the key. */
            unsigned key = n - 6u;

            if (n < 6u + 16u || key > EAPOL_GTK_MAX) {
                return EAPOL_EMALFORMED;
            }
            out->gtk = true;
            out->gtk_index = (uint8_t)(e[4] & 0x03u);
            out->gtk_tx = (e[4] & 0x04u) != 0;
            out->gtk_key = e + 6;
            out->gtk_length = key;
        }

        at += 2u + n;
    }

    return EAPOL_OK;
}

bool eapol_supplicant_start(struct eapol_supplicant *s,
                            const struct wpa_crypto *crypto,
                            const uint8_t pmk[EAPOL_PMK],
                            const uint8_t aa[6], const uint8_t spa[6],
                            uint32_t akm,
                            const uint8_t *own_rsn, unsigned own_rsn_length,
                            const uint8_t *ap_rsn, unsigned ap_rsn_length)
{
    memset(s, 0, sizeof *s);

    if (akm != IEEE80211_AKM_PSK && akm != IEEE80211_AKM_PSK_SHA256) {
        return false;
    }
    if (own_rsn_length == 0 || own_rsn_length > sizeof s->own_rsn
        || ap_rsn_length == 0 || ap_rsn_length > sizeof s->ap_rsn) {
        return false;
    }

    s->crypto = crypto;
    memcpy(s->pmk, pmk, EAPOL_PMK);
    memcpy(s->aa, aa, 6);
    memcpy(s->spa, spa, 6);
    s->akm = akm;
    memcpy(s->own_rsn, own_rsn, own_rsn_length);
    s->own_rsn_length = own_rsn_length;
    memcpy(s->ap_rsn, ap_rsn, ap_rsn_length);
    s->ap_rsn_length = ap_rsn_length;

    return true;
}

/* The descriptor version the AKM calls for (12.7.2): PSK's MIC is
 * HMAC-SHA1, PSK-SHA256's is AES-CMAC. */
static unsigned descriptor_version(const struct eapol_supplicant *s)
{
    return s->akm == IEEE80211_AKM_PSK_SHA256 ? EAPOL_VERSION_CMAC
                                              : EAPOL_VERSION_SHA1;
}

/* The MIC with `kck`, the first 16 bytes of a PTK. */
static void mic(const struct eapol_supplicant *s, const uint8_t *kck,
                const uint8_t *frame, unsigned length, uint8_t out[EAPOL_MIC])
{
    if (descriptor_version(s) == EAPOL_VERSION_CMAC) {
        s->crypto->mic_cmac(kck, frame, length, out);
    } else {
        s->crypto->mic_sha1(kck, frame, length, out);
    }
}

/* The frame's MIC against one computed over it with the field zeroed. */
static bool mic_good(const struct eapol_supplicant *s, const uint8_t *kck,
                     const uint8_t *frame, const struct eapol_key *k)
{
    uint8_t copy[EAPOL_FRAME_MAX], want[EAPOL_MIC];

    if (k->length > sizeof copy) {
        return false;
    }

    memcpy(copy, frame, k->length);
    memset(copy + EAPOL_MIC_OFFSET, 0, EAPOL_MIC);
    mic(s, kck, copy, k->length, want);

    return same(want, k->mic, EAPOL_MIC);
}

/* A reply, built and signed with the KCK. */
static int reply_with_mic(const struct eapol_supplicant *s,
                          const uint8_t *kck, uint16_t info,
                          uint64_t replay, const uint8_t *nonce,
                          const uint8_t *data, unsigned data_length,
                          uint8_t *out, unsigned room, unsigned *length)
{
    uint8_t sum[EAPOL_MIC];
    unsigned n = eapol_build_key(out, room,
                                 (uint16_t)(info | descriptor_version(s)
                                            | EAPOL_INFO_MIC),
                                 0, replay, nonce, 0, data, data_length);

    if (n == 0) {
        return EAPOL_EROOM;
    }

    /* Into a copy first: the MIC is over the frame with its own field
     * zero, and a MIC written in place while it is computed would be over
     * itself. */
    mic(s, kck, out, n, sum);
    memcpy(out + EAPOL_MIC_OFFSET, sum, EAPOL_MIC);
    *length = n;

    return EAPOL_OK;
}

/*
 * Encrypted key data unwrapped into `plain`, or the plain key data copied
 * when the frame did not set Encrypted Key Data. In RSN it always does
 * when there is a key in it.
 */
static int key_data(const struct eapol_supplicant *s, const uint8_t *kek,
                    const struct eapol_key *k, uint8_t *plain,
                    unsigned *length)
{
    if (!(k->info & EAPOL_INFO_ENCRYPTED)) {
        return EAPOL_EMALFORMED;
    }
    if (k->data_length < 24u || k->data_length % 8u != 0
        || k->data_length - 8u > EAPOL_FRAME_MAX) {
        return EAPOL_EMALFORMED;
    }
    if (!s->crypto->unwrap(kek, k->data, k->data_length, plain)) {
        return EAPOL_EUNWRAP;
    }

    *length = k->data_length - 8u;

    return EAPOL_OK;
}

/* A GTK handed out to install, unless it is the one already in. */
static void group_key(struct eapol_supplicant *s, const struct eapol_kdes *kd,
                      const struct eapol_key *k, struct eapol_install *install)
{
    if (s->gtk_installed && kd->gtk_length == s->gtk_length
        && kd->gtk_index == s->gtk_index
        && memcmp(kd->gtk_key, s->gtk, kd->gtk_length) == 0) {
        return;
    }

    s->gtk_installed = true;
    memcpy(s->gtk, kd->gtk_key, kd->gtk_length);
    s->gtk_length = kd->gtk_length;
    s->gtk_index = kd->gtk_index;

    install->group = true;
    memcpy(install->gtk, kd->gtk_key, kd->gtk_length);
    install->gtk_length = kd->gtk_length;
    install->gtk_index = kd->gtk_index;
    memcpy(install->rsc, k->rsc, 8);
}

/*
 * Message 1 (12.7.6.2): a new ANonce. The PTK is derived now, with a fresh
 * SNonce, as the TPTK - temporary until message 3's MIC is good under it,
 * so a message 1 forged in the middle of an association cannot take the
 * keys in use away (12.7.6.1).
 */
static int message1(struct eapol_supplicant *s, const struct eapol_key *k,
                    const uint8_t snonce[EAPOL_NONCE], uint8_t *reply,
                    unsigned room, unsigned *reply_length)
{
    memcpy(s->anonce, k->nonce, EAPOL_NONCE);
    memcpy(s->snonce, snonce, EAPOL_NONCE);
    s->have_anonce = true;

    s->crypto->ptk(s->pmk, s->aa, s->spa, s->anonce, s->snonce,
                   s->akm == IEEE80211_AKM_PSK_SHA256, s->tptk);

    /* Message 2: Pairwise and MIC, the SNonce, and the station's RSN
     * element as key data, under message 1's replay counter. */
    return reply_with_mic(s, s->tptk, EAPOL_INFO_PAIRWISE, k->replay,
                          s->snonce,
                          s->own_rsn, s->own_rsn_length, reply, room,
                          reply_length);
}

/* Message 3 (12.7.6.4): the ANonce again, the MIC, the access point's RSN
 * element as its beacon had it, and the GTK. */
static int message3(struct eapol_supplicant *s, const uint8_t *frame,
                    const struct eapol_key *k, uint8_t *reply, unsigned room,
                    unsigned *reply_length, struct eapol_install *install)
{
    uint8_t plain[EAPOL_FRAME_MAX];
    struct eapol_kdes kd;
    unsigned plain_length;
    bool fresh;
    int r;

    if (!s->have_anonce) {
        return EAPOL_ESTATE;
    }
    if (!same(k->nonce, s->anonce, EAPOL_NONCE)) {
        return EAPOL_EANONCE;
    }
    if (!mic_good(s, s->tptk, frame, k)) {
        return EAPOL_EMIC;
    }

    /* The MIC is good: this counter is the newest valid one, and the TPTK
     * is the PTK. A message 3 sent again derives the same one. */
    s->replay = k->replay;
    s->replay_set = true;
    fresh = !s->ptk_installed || !same(s->ptk + 32, s->tptk + 32, 16);
    memcpy(s->ptk, s->tptk, EAPOL_PTK);

    r = key_data(s, s->ptk + 16, k, plain, &plain_length);
    if (r != EAPOL_OK) {
        return r;
    }
    r = eapol_parse_kdes(plain, plain_length, &kd);
    if (r != EAPOL_OK) {
        return r;
    }

    if (kd.rsn == 0 || kd.rsn_length != s->ap_rsn_length
        || memcmp(kd.rsn, s->ap_rsn, kd.rsn_length) != 0) {
        return EAPOL_EIE;
    }
    if (!kd.gtk) {
        return EAPOL_ENOGTK;
    }

    /* Message 4: Pairwise, MIC and Secure, no nonce and no data. */
    r = reply_with_mic(s, s->ptk, EAPOL_INFO_PAIRWISE | EAPOL_INFO_SECURE,
                       k->replay, 0, 0, 0, reply, room, reply_length);
    if (r != EAPOL_OK) {
        return r;
    }

    if (fresh) {
        s->ptk_installed = true;
        install->pairwise = true;
        memcpy(install->tk, s->ptk + 32, 16);
    }

    group_key(s, &kd, k, install);

    return EAPOL_OK;
}

/* Group key message 1 (12.7.7.2): a new GTK under the PTK's keys. */
static int group1(struct eapol_supplicant *s, const uint8_t *frame,
                  const struct eapol_key *k, uint8_t *reply, unsigned room,
                  unsigned *reply_length, struct eapol_install *install)
{
    uint8_t plain[EAPOL_FRAME_MAX];
    struct eapol_kdes kd;
    unsigned plain_length;
    int r;

    if (!s->ptk_installed) {
        return EAPOL_ESTATE;
    }
    if (!mic_good(s, s->ptk, frame, k)) {
        return EAPOL_EMIC;
    }

    s->replay = k->replay;
    s->replay_set = true;

    r = key_data(s, s->ptk + 16, k, plain, &plain_length);
    if (r != EAPOL_OK) {
        return r;
    }
    r = eapol_parse_kdes(plain, plain_length, &kd);
    if (r != EAPOL_OK) {
        return r;
    }
    if (!kd.gtk) {
        return EAPOL_ENOGTK;
    }

    /* Message 2: MIC and Secure, a group key (Pairwise clear). */
    r = reply_with_mic(s, s->ptk, EAPOL_INFO_SECURE, k->replay, 0, 0, 0, reply,
                       room, reply_length);
    if (r != EAPOL_OK) {
        return r;
    }

    group_key(s, &kd, k, install);

    return EAPOL_OK;
}

int eapol_supplicant_receive(struct eapol_supplicant *s,
                             const uint8_t *frame, unsigned length,
                             const uint8_t snonce[EAPOL_NONCE],
                             uint8_t *reply, unsigned room,
                             unsigned *reply_length, int *what,
                             struct eapol_install *install)
{
    struct eapol_key k;
    uint16_t info;
    int r;

    *reply_length = 0;
    *what = 0;
    memset(install, 0, sizeof *install);

    r = eapol_parse_key(frame, length, &k);
    if (r != EAPOL_OK) {
        return r;
    }
    info = k.info;

    /* Only an access point's messages: Ack set, and none of the bits a
     * supplicant sends. */
    if (!(info & EAPOL_INFO_ACK)
        || (info & (EAPOL_INFO_REQUEST | EAPOL_INFO_ERROR))) {
        return EAPOL_ETYPE;
    }
    if ((info & EAPOL_INFO_VERSION) != descriptor_version(s)) {
        return EAPOL_EMALFORMED;
    }

    if (s->replay_set && k.replay <= s->replay) {
        return EAPOL_EREPLAY;
    }

    if (info & EAPOL_INFO_PAIRWISE) {
        if (!(info & EAPOL_INFO_MIC)) {
            r = message1(s, &k, snonce, reply, room, reply_length);
            if (r == EAPOL_OK) {
                *what = EAPOL_SENT_MSG2;
            }
            return r;
        }

        if ((info & EAPOL_INFO_INSTALL) && (info & EAPOL_INFO_SECURE)) {
            r = message3(s, frame, &k, reply, room, reply_length, install);
            if (r == EAPOL_OK) {
                *what = EAPOL_SENT_MSG4;
            }
            return r;
        }

        return EAPOL_ETYPE;
    }

    if ((info & EAPOL_INFO_MIC) && (info & EAPOL_INFO_SECURE)) {
        r = group1(s, frame, &k, reply, room, reply_length, install);
        if (r == EAPOL_OK) {
            *what = EAPOL_SENT_GROUP2;
        }
        return r;
    }

    return EAPOL_ETYPE;
}
