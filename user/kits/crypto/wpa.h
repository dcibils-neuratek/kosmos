/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_CRYPTO_WPA_H
#define KOSMOS_CRYPTO_WPA_H

#include <stddef.h>
#include <stdint.h>

/*
 * What WPA2-Personal needs from the Crypto Kit (`docs/release1.md`, R1-3,
 * step W4): the PMK from a passphrase, the 802.11 PRF and the pairwise key
 * expansion, the EAPOL-Key MIC in both key descriptor versions, AES key
 * wrap (RFC 3394) for the group key, and CCMP over an 802.11 data frame.
 * Everything takes the caller's buffers and allocates nothing.
 *
 * Held to IEEE 802.11's and the RFCs' vectors, and to a real four-way
 * handshake, by `tools/test_wpa.c`.
 *
 * A header of its own beside the kit's files for now, as `argon2.h` is:
 * written by a lane that was not to touch `user/include/`, for the main
 * session to fold into `crypto.h` when it wants.
 */

/* PBKDF2 (RFC 8018 5.2) with HMAC-SHA1 as its PRF, `out_bytes` of key. */
void pbkdf2_hmac_sha1(const void *password, size_t password_bytes,
                      const void *salt, size_t salt_bytes,
                      uint32_t iterations, uint8_t *out, size_t out_bytes);

/* The PMK of WPA2-Personal (802.11-2016 J.4.1): PBKDF2-HMAC-SHA1 over the
 * passphrase with the SSID as salt, 4096 iterations, 32 bytes. Answers -1,
 * and makes nothing, for a passphrase outside 8 to 63 bytes or an SSID
 * outside 1 to 32. A 64-digit hexadecimal PSK is the PMK itself and does
 * not come here. */
int wpa_pmk(const char *passphrase, size_t passphrase_bytes,
            const uint8_t *ssid, size_t ssid_bytes, uint8_t out[32]);

/* The 802.11 PRF (802.11-2016 12.7.1.2), PRF-128 to PRF-512 and any other
 * length: HMAC-SHA1(K, label || 0 || data || i), i from 0, concatenated.
 * `label` is a C string; its NUL is the 0 between label and data. */
void wpa_prf_sha1(const void *key, size_t key_bytes, const char *label,
                  const void *data, size_t data_bytes,
                  uint8_t *out, size_t out_bytes);

/* The pairwise key expansion (12.7.1.3): PRF over "Pairwise key expansion"
 * with min(AA,SPA) || max(AA,SPA) || min(ANonce,SNonce) ||
 * max(ANonce,SNonce). For CCMP-128 the PTK is 48 bytes: KCK, KEK, TK, 16
 * each, at the offsets below. */
#define WPA_PTK_CCMP_BYTES 48
#define WPA_KCK_OFFSET      0
#define WPA_KEK_OFFSET     16
#define WPA_TK_OFFSET      32
#define WPA_KCK_BYTES      16
#define WPA_KEK_BYTES      16
#define WPA_TK_BYTES       16

void wpa_ptk(const uint8_t pmk[32], const uint8_t aa[6], const uint8_t spa[6],
             const uint8_t anonce[32], const uint8_t snonce[32],
             uint8_t *out, size_t out_bytes);

static inline const uint8_t *wpa_ptk_kck(const uint8_t *ptk) { return ptk + WPA_KCK_OFFSET; }
static inline const uint8_t *wpa_ptk_kek(const uint8_t *ptk) { return ptk + WPA_KEK_OFFSET; }
static inline const uint8_t *wpa_ptk_tk(const uint8_t *ptk)  { return ptk + WPA_TK_OFFSET; }

/* The EAPOL-Key MIC (12.7.2): HMAC-SHA1 cut to 16 bytes for key descriptor
 * version 2, AES-128-CMAC for version 3, over what it is handed. */
void wpa_mic_sha1(const uint8_t kck[16], const void *frame, size_t bytes,
                  uint8_t out[16]);
void wpa_mic_cmac(const uint8_t kck[16], const void *frame, size_t bytes,
                  uint8_t out[16]);

/* The same over a whole EAPOL-Key frame (from the EAPOL header, version
 * byte first) as it arrived, with its MIC field counted as zeros where it
 * lies, so nothing is copied. The version is read from the frame's Key
 * Information. `wpa_eapol_mic` answers -1 for a frame too short to be an
 * EAPOL-Key frame or a version other than 2 or 3; `wpa_eapol_mic_check`
 * answers 0 when the frame's MIC is right, compared in constant time, and
 * -1 otherwise. */
#define WPA_EAPOL_MIC_OFFSET 81
#define WPA_EAPOL_MIN_BYTES  99

int wpa_eapol_mic(const uint8_t kck[16], const uint8_t *frame, size_t bytes,
                  uint8_t out[16]);
int wpa_eapol_mic_check(const uint8_t kck[16], const uint8_t *frame, size_t bytes);

/* AES key wrap (RFC 3394 2.2), with a KEK of 16, 24 or 32 bytes. `wrap`
 * takes `in_bytes` of plaintext, a multiple of 8 and at least 16, and
 * writes `in_bytes + 8`. `unwrap` takes `in_bytes` of ciphertext, a
 * multiple of 8 and at least 24, writes `in_bytes - 8`, and answers 0 only
 * when the integrity value is RFC 3394's A6A6A6A6A6A6A6A6, compared in
 * constant time; otherwise -1, with `out` zeroed. Both answer -1 for a
 * length or KEK they do not take. `out` may not overlap `in`. */
int aes_key_wrap(const uint8_t *kek, size_t kek_bytes,
                 const uint8_t *in, size_t in_bytes, uint8_t *out);
int aes_key_unwrap(const uint8_t *kek, size_t kek_bytes,
                   const uint8_t *in, size_t in_bytes, uint8_t *out);

/* The length of an 802.11 MAC header, from its Frame Control: 24, with 6
 * more for a fourth address, 2 for QoS Control and 4 for HT Control. */
size_t wpa_80211_header_bytes(const uint8_t *frame);

/* CCMP-128 (802.11-2016 12.5.3) over a data or management frame, in place.
 *
 * `seal` takes a frame laid out as its MAC header, 8 bytes of room for the
 * CCMP header, `data_bytes` of plaintext and 8 bytes of room for the MIC.
 * It sets the Protected bit, writes the CCMP header from `pn` (48 bits) and
 * `key_id`, encrypts the data where it lies and writes the MIC after it.
 * Answers the whole frame's length.
 *
 * `open` takes a protected frame of `bytes`, checks its MIC and decrypts
 * its data in place, where it lay (after the CCMP header), and answers the
 * data's length, with its PN in `pn`; the replay check against it is the
 * caller's. Answers -1 for a frame that is too short or whose CCMP header
 * lacks the Extended IV bit, and -1 with the data zeroed for a MIC that
 * does not match. */
long wpa_ccmp_seal(const uint8_t tk[16], uint8_t *frame, size_t data_bytes,
                   uint64_t pn, unsigned key_id);
long wpa_ccmp_open(const uint8_t tk[16], uint8_t *frame, size_t bytes,
                   uint64_t *pn);

#endif /* KOSMOS_CRYPTO_WPA_H */
