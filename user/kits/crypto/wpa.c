/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The cryptography of WPA2-Personal (`docs/release1.md`, R1-3, step W4),
 * for `wifid` and for the simulated access point that tests it.
 *
 * **Nothing here is a cipher or a hash.** SHA-1 and HMAC are BearSSL's
 * (`br_sha1_vtable`, `br_hmac_*`), AES is the kit's one choice of BearSSL's
 * (`crypto_aes_ctrcbc()` in `cmac.c`: AES-NI where the processor has it,
 * constant-time `aes_ct64` everywhere else), and CMAC and CCM are the kit's
 * own doors (`crypto_aes_cmac`, `crypto_aes_ccm_seal`/`_open`). What this
 * file adds is the way 802.11 composes them:
 *
 *   - PBKDF2-HMAC-SHA1, which turns a passphrase and an SSID into the PMK;
 *   - the 802.11 PRF on HMAC-SHA1, and the pairwise key expansion on it,
 *     which turns the PMK and both sides' addresses and nonces into the
 *     KCK, the KEK and the TK;
 *   - the EAPOL-Key MIC, which proves each handshake message was made by
 *     somebody holding the KCK;
 *   - AES key wrap (RFC 3394), the envelope the group key arrives in, in
 *     message 3 of the four-way handshake and in the group-key handshake;
 *   - and CCMP, which is AES-CCM with an AAD and a nonce built from the
 *     802.11 header, for the simulator and for a card that leaves it to us.
 *
 * Plain C: every loop over bytes is BearSSL's or the kit's, and what is
 * left is a few blocks of bookkeeping. Nothing is allocated.
 *
 * What is compared against a secret - a MIC, the unwrap's integrity value -
 * is compared in constant time, by `same` below. Held to IEEE 802.11's,
 * RFC 3394's and RFC 6070's vectors and to a captured four-way handshake by
 * `tools/test_wpa.c`.
 */

#include <bearssl.h>

#include "crypto.h"
#include "wpa.h"

/* Equal or not, in time that depends only on the length. */
static int same(const uint8_t *a, const uint8_t *b, size_t bytes)
{
    uint8_t d = 0;

    for (size_t i = 0; i < bytes; i++) d |= a[i] ^ b[i];
    return d == 0;
}

static void copy(uint8_t *to, const uint8_t *from, size_t bytes)
{
    for (size_t i = 0; i < bytes; i++) to[i] = from[i];
}

static void zero(uint8_t *p, size_t bytes)
{
    for (size_t i = 0; i < bytes; i++) p[i] = 0;
}

/*------------------------------------------------------------------------
 * PBKDF2-HMAC-SHA1 (RFC 8018 5.2) and the PMK.
 *
 * Block i of the key is U1 ^ U2 ^ ... ^ Uc, where U1 = HMAC(P, S || i) with
 * i a 32-bit big-endian count from 1, and each U after it is the HMAC of
 * the one before. BearSSL's key context holds the inner and outer pads
 * already hashed, so each of the 4096 rounds costs two SHA-1 blocks.
 *----------------------------------------------------------------------*/

void pbkdf2_hmac_sha1(const void *password, size_t password_bytes,
                      const void *salt, size_t salt_bytes,
                      uint32_t iterations, uint8_t *out, size_t out_bytes)
{
    br_hmac_key_context kc;
    br_hmac_context hc;
    uint8_t u[20], t[20], count[4];
    uint32_t block;
    size_t done = 0;

    br_hmac_key_init(&kc, &br_sha1_vtable, password, password_bytes);

    for (block = 1; done < out_bytes; block++) {
        size_t n = out_bytes - done < 20 ? out_bytes - done : 20;

        count[0] = (uint8_t)(block >> 24);
        count[1] = (uint8_t)(block >> 16);
        count[2] = (uint8_t)(block >> 8);
        count[3] = (uint8_t)block;

        br_hmac_init(&hc, &kc, 0);
        br_hmac_update(&hc, salt, salt_bytes);
        br_hmac_update(&hc, count, 4);
        br_hmac_out(&hc, u);
        copy(t, u, 20);

        for (uint32_t j = 1; j < iterations; j++) {
            br_hmac_init(&hc, &kc, 0);
            br_hmac_update(&hc, u, 20);
            br_hmac_out(&hc, u);
            for (unsigned k = 0; k < 20; k++) t[k] ^= u[k];
        }

        copy(out + done, t, n);
        done += n;
    }

    zero(u, sizeof u);
    zero(t, sizeof t);
}

int wpa_pmk(const char *passphrase, size_t passphrase_bytes,
            const uint8_t *ssid, size_t ssid_bytes, uint8_t out[32])
{
    if (passphrase_bytes < 8 || passphrase_bytes > 63 ||
        ssid_bytes < 1 || ssid_bytes > 32)
        return -1;

    pbkdf2_hmac_sha1(passphrase, passphrase_bytes, ssid, ssid_bytes,
                     4096, out, 32);
    return 0;
}

/*------------------------------------------------------------------------
 * The 802.11 PRF and the pairwise key expansion.
 *----------------------------------------------------------------------*/

void wpa_prf_sha1(const void *key, size_t key_bytes, const char *label,
                  const void *data, size_t data_bytes,
                  uint8_t *out, size_t out_bytes)
{
    br_hmac_key_context kc;
    br_hmac_context hc;
    uint8_t block[20], i = 0;
    size_t label_bytes = 0, done = 0;

    while (label[label_bytes] != '\0') label_bytes++;

    br_hmac_key_init(&kc, &br_sha1_vtable, key, key_bytes);

    while (done < out_bytes) {
        size_t n = out_bytes - done < 20 ? out_bytes - done : 20;

        /* label || 0 || data || i: the label's own NUL is the 0. */
        br_hmac_init(&hc, &kc, 0);
        br_hmac_update(&hc, label, label_bytes + 1);
        br_hmac_update(&hc, data, data_bytes);
        br_hmac_update(&hc, &i, 1);
        br_hmac_out(&hc, block);

        copy(out + done, block, n);
        done += n;
        i++;
    }

    zero(block, sizeof block);
}

/* Which of two byte strings sorts first, read as big-endian numbers, which
 * is what 802.11's Min and Max mean. Addresses and nonces both cross the air
 * in the clear, so this may take whatever time it likes. */
static int less(const uint8_t *a, const uint8_t *b, size_t bytes)
{
    for (size_t i = 0; i < bytes; i++)
        if (a[i] != b[i]) return a[i] < b[i];
    return 0;
}

void wpa_ptk(const uint8_t pmk[32], const uint8_t aa[6], const uint8_t spa[6],
             const uint8_t anonce[32], const uint8_t snonce[32],
             uint8_t *out, size_t out_bytes)
{
    uint8_t data[6 + 6 + 32 + 32];
    int a_first = less(aa, spa, 6), an_first = less(anonce, snonce, 32);

    copy(data,      a_first ? aa : spa, 6);
    copy(data + 6,  a_first ? spa : aa, 6);
    copy(data + 12, an_first ? anonce : snonce, 32);
    copy(data + 44, an_first ? snonce : anonce, 32);

    wpa_prf_sha1(pmk, 32, "Pairwise key expansion", data, sizeof data,
                 out, out_bytes);
}

/*------------------------------------------------------------------------
 * The EAPOL-Key MIC.
 *
 * An EAPOL-Key frame, from its EAPOL header: version (1), type (1), body
 * length (2), descriptor type (1), Key Information (2), key length (2),
 * replay counter (8), nonce (32), IV (16), RSC (8), reserved (8), MIC (16),
 * key data length (2) and the key data. So the MIC lies at byte 81 and the
 * fixed part ends at 99. The MIC is computed over the whole frame with its
 * own field zero, which here means the frame is fed in three pieces with
 * sixteen zeros in the middle, and nothing is copied.
 *----------------------------------------------------------------------*/

static const uint8_t zeros[16];

void wpa_mic_sha1(const uint8_t kck[16], const void *frame, size_t bytes,
                  uint8_t out[16])
{
    br_hmac_key_context kc;
    br_hmac_context hc;

    br_hmac_key_init(&kc, &br_sha1_vtable, kck, 16);
    br_hmac_init(&hc, &kc, 16);
    br_hmac_update(&hc, frame, bytes);
    br_hmac_out(&hc, out);
}

void wpa_mic_cmac(const uint8_t kck[16], const void *frame, size_t bytes,
                  uint8_t out[16])
{
    crypto_aes_cmac(kck, 16, frame, bytes, out);
}

int wpa_eapol_mic(const uint8_t kck[16], const uint8_t *frame, size_t bytes,
                  uint8_t out[16])
{
    const uint8_t *after = frame + WPA_EAPOL_MIC_OFFSET + 16;
    size_t rest;
    unsigned version;

    if (bytes < WPA_EAPOL_MIN_BYTES)
        return -1;
    rest = bytes - (WPA_EAPOL_MIC_OFFSET + 16);
    version = frame[6] & 7;         /* Key Information's low three bits */

    if (version == 2) {
        br_hmac_key_context kc;
        br_hmac_context hc;

        br_hmac_key_init(&kc, &br_sha1_vtable, kck, 16);
        br_hmac_init(&hc, &kc, 16);
        br_hmac_update(&hc, frame, WPA_EAPOL_MIC_OFFSET);
        br_hmac_update(&hc, zeros, 16);
        br_hmac_update(&hc, after, rest);
        br_hmac_out(&hc, out);
        return 0;
    }

    if (version == 3) {
        struct crypto_cmac c;

        crypto_cmac_init(&c, kck, 16);
        crypto_cmac_update(&c, frame, WPA_EAPOL_MIC_OFFSET);
        crypto_cmac_update(&c, zeros, 16);
        crypto_cmac_update(&c, after, rest);
        crypto_cmac_final(&c, out);
        return 0;
    }

    return -1;
}

int wpa_eapol_mic_check(const uint8_t kck[16], const uint8_t *frame, size_t bytes)
{
    uint8_t mic[16];

    if (wpa_eapol_mic(kck, frame, bytes, mic) != 0)
        return -1;
    return same(mic, frame + WPA_EAPOL_MIC_OFFSET, 16) ? 0 : -1;
}

/*------------------------------------------------------------------------
 * AES key wrap (RFC 3394).
 *
 * Six passes over the key's 64-bit halves, each step one AES block of the
 * running integrity value A beside one half R[i], with A XORed by a step
 * count t so that no two steps are alike. Unwrapping runs the steps
 * backwards with the AES inverse, and A comes out as the initial value only
 * if nothing was changed and the KEK was right.
 *
 * AES forwards is a CBC-MAC of one block from a zero chain, through the
 * kit's CTR+CBC-MAC class, as `cmac.c` computes AES(K, 0). Backwards is
 * BearSSL's CBC decryption of one block from a zero IV, chosen as the kit
 * chooses: AES-NI where the processor has it, `aes_ct64` everywhere else.
 *----------------------------------------------------------------------*/

static const uint8_t wrap_iv[8] = {
    0xa6, 0xa6, 0xa6, 0xa6, 0xa6, 0xa6, 0xa6, 0xa6
};

static const br_block_cbcdec_class *aes_cbcdec(void)
{
    const br_block_cbcdec_class *ni = br_aes_x86ni_cbcdec_get_vtable();

    return ni != NULL ? ni : &br_aes_ct64_cbcdec_vtable;
}

static void xor_count(uint8_t a[8], uint64_t t)
{
    for (int k = 7; k >= 0; k--, t >>= 8) a[k] ^= (uint8_t)t;
}

int aes_key_wrap(const uint8_t *kek, size_t kek_bytes,
                 const uint8_t *in, size_t in_bytes, uint8_t *out)
{
    const br_block_ctrcbc_class *vt = crypto_aes_ctrcbc();
    br_aes_gen_ctrcbc_keys aes;
    size_t n = in_bytes / 8;
    uint8_t a[8], b[16];

    if ((kek_bytes != 16 && kek_bytes != 24 && kek_bytes != 32) ||
        in_bytes % 8 != 0 || n < 2)
        return -1;

    vt->init(&aes.vtable, kek, kek_bytes);
    copy(a, wrap_iv, 8);
    copy(out + 8, in, in_bytes);

    for (unsigned j = 0; j < 6; j++) {
        for (size_t i = 1; i <= n; i++) {
            uint8_t *r = out + 8 * i;
            uint8_t chain[16] = { 0 };

            copy(b, a, 8);
            copy(b + 8, r, 8);
            vt->mac(&aes.vtable, chain, b, 16);
            copy(a, chain, 8);
            xor_count(a, (uint64_t)n * j + i);
            copy(r, chain + 8, 8);
        }
    }

    copy(out, a, 8);
    zero(b, sizeof b);
    return 0;
}

int aes_key_unwrap(const uint8_t *kek, size_t kek_bytes,
                   const uint8_t *in, size_t in_bytes, uint8_t *out)
{
    const br_block_cbcdec_class *vt = aes_cbcdec();
    br_aes_gen_cbcdec_keys aes;
    size_t n;
    uint8_t a[8], b[16];

    if ((kek_bytes != 16 && kek_bytes != 24 && kek_bytes != 32) ||
        in_bytes % 8 != 0 || in_bytes < 24)
        return -1;
    n = in_bytes / 8 - 1;

    vt->init(&aes.vtable, kek, kek_bytes);
    copy(a, in, 8);
    copy(out, in + 8, in_bytes - 8);

    for (int j = 5; j >= 0; j--) {
        for (size_t i = n; i >= 1; i--) {
            uint8_t *r = out + 8 * (i - 1);
            uint8_t iv[16] = { 0 };

            copy(b, a, 8);
            xor_count(b, (uint64_t)n * (unsigned)j + i);
            copy(b + 8, r, 8);
            vt->run(&aes.vtable, iv, b, 16);
            copy(a, b, 8);
            copy(r, b + 8, 8);
        }
    }

    zero(b, sizeof b);
    if (!same(a, wrap_iv, 8)) {
        zero(out, in_bytes - 8);
        return -1;
    }
    return 0;
}

/*------------------------------------------------------------------------
 * CCMP-128 (802.11-2016 12.5.3).
 *
 * AES-CCM with a 16-byte TK, a 13-byte nonce and an 8-byte MIC, over the
 * frame body after an 8-byte CCMP header that carries the 48-bit packet
 * number. The AAD is the MAC header with every field that may change in
 * flight masked to zero (12.5.3.3.3): in Frame Control the subtype's QoS
 * bits of a data frame, Retry, Power Management and More Data, the
 * Protected bit always one, and Order masked in a QoS data frame; the
 * Sequence Control's sequence number, keeping the fragment number; and of
 * QoS Control only the TID. HT Control is left out. The nonce is a flags
 * byte (the TID, and bit 4 for a management frame), the transmitter's
 * address A2 and the PN, most significant byte first.
 *----------------------------------------------------------------------*/

#define FC1_TODS_FROMDS 0x03
#define FC1_RETRY       0x08
#define FC1_PWRMGT      0x10
#define FC1_MOREDATA    0x20
#define FC1_PROTECTED   0x40
#define FC1_ORDER       0x80

static unsigned frame_type(const uint8_t *frame) { return (frame[0] >> 2) & 3; }

static int is_qos_data(const uint8_t *frame)
{
    return frame_type(frame) == 2 && (frame[0] & 0x80) != 0;
}

static int has_a4(const uint8_t *frame)
{
    return frame_type(frame) == 2 && (frame[1] & FC1_TODS_FROMDS) == FC1_TODS_FROMDS;
}

size_t wpa_80211_header_bytes(const uint8_t *frame)
{
    size_t bytes = 24;

    if (has_a4(frame)) bytes += 6;
    if (is_qos_data(frame)) bytes += 2;
    if ((frame[1] & FC1_ORDER) && (is_qos_data(frame) || frame_type(frame) == 0))
        bytes += 4;
    return bytes;
}

/* The AAD (22 to 30 bytes) and the nonce (13) of a frame; answers the AAD's
 * length. */
static size_t aad_and_nonce(const uint8_t *frame, const uint8_t ccmp[8],
                            uint8_t aad[30], uint8_t nonce[13])
{
    size_t len = 0, qc = has_a4(frame) ? 30 : 24;
    uint8_t fc0 = frame[0], fc1 = frame[1], tid = 0;

    if (frame_type(frame) == 2) fc0 &= 0x8f;
    fc1 &= (uint8_t)~(FC1_RETRY | FC1_PWRMGT | FC1_MOREDATA);
    fc1 |= FC1_PROTECTED;
    if (is_qos_data(frame)) fc1 &= (uint8_t)~FC1_ORDER;

    aad[len++] = fc0;
    aad[len++] = fc1;
    copy(aad + len, frame + 4, 18);     /* A1, A2, A3 */
    len += 18;
    aad[len++] = frame[22] & 0x0f;      /* the fragment number alone */
    aad[len++] = 0;
    if (has_a4(frame)) {
        copy(aad + len, frame + 24, 6);
        len += 6;
    }
    if (is_qos_data(frame)) {
        tid = frame[qc] & 0x0f;
        aad[len++] = tid;
        aad[len++] = 0;
    }

    nonce[0] = (uint8_t)(tid | (frame_type(frame) == 0 ? 0x10 : 0));
    copy(nonce + 1, frame + 10, 6);     /* A2 */
    nonce[7]  = ccmp[7];                /* PN5 ... */
    nonce[8]  = ccmp[6];
    nonce[9]  = ccmp[5];
    nonce[10] = ccmp[4];
    nonce[11] = ccmp[1];
    nonce[12] = ccmp[0];                /* ... PN0 */
    return len;
}

long wpa_ccmp_seal(const uint8_t tk[16], uint8_t *frame, size_t data_bytes,
                   uint64_t pn, unsigned key_id)
{
    size_t hdr;
    uint8_t *ccmp, aad[30], nonce[13];
    size_t aad_bytes;

    frame[1] |= FC1_PROTECTED;
    hdr = wpa_80211_header_bytes(frame);
    ccmp = frame + hdr;

    ccmp[0] = (uint8_t)pn;
    ccmp[1] = (uint8_t)(pn >> 8);
    ccmp[2] = 0;
    ccmp[3] = (uint8_t)(0x20 | (key_id & 3) << 6);  /* Extended IV, key ID */
    ccmp[4] = (uint8_t)(pn >> 16);
    ccmp[5] = (uint8_t)(pn >> 24);
    ccmp[6] = (uint8_t)(pn >> 32);
    ccmp[7] = (uint8_t)(pn >> 40);

    aad_bytes = aad_and_nonce(frame, ccmp, aad, nonce);
    if (crypto_aes_ccm_seal(tk, 16, nonce, 13, aad, aad_bytes,
                            ccmp + 8, data_bytes, ccmp + 8 + data_bytes, 8) != 0)
        return -1;
    return (long)(hdr + 8 + data_bytes + 8);
}

long wpa_ccmp_open(const uint8_t tk[16], uint8_t *frame, size_t bytes,
                   uint64_t *pn)
{
    size_t hdr, data_bytes, aad_bytes;
    uint8_t *ccmp, aad[30], nonce[13];

    if (bytes < 24)
        return -1;
    hdr = wpa_80211_header_bytes(frame);
    if (bytes < hdr + 8 + 8)
        return -1;
    ccmp = frame + hdr;
    if ((ccmp[3] & 0x20) == 0)
        return -1;
    data_bytes = bytes - hdr - 16;

    *pn = (uint64_t)ccmp[0] | (uint64_t)ccmp[1] << 8 |
          (uint64_t)ccmp[4] << 16 | (uint64_t)ccmp[5] << 24 |
          (uint64_t)ccmp[6] << 32 | (uint64_t)ccmp[7] << 40;

    aad_bytes = aad_and_nonce(frame, ccmp, aad, nonce);
    if (crypto_aes_ccm_open(tk, 16, nonce, 13, aad, aad_bytes,
                            ccmp + 8, data_bytes, ccmp + 8 + data_bytes, 8) != 0)
        return -1;
    return (long)data_bytes;
}
