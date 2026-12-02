/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The cryptography of WPA2-Personal (`user/kits/crypto/wpa.c`) against
 * published vectors and a real four-way handshake.
 *
 * Where each comes from:
 *
 *   PBKDF2-SHA1   RFC 6070's vectors, but for the one of 16,777,216
 *                 iterations: "password"/"salt" at 1, 2 and 4096, the long
 *                 password and salt at 4096, and "pass\0word"/"sa\0lt",
 *                 which a length-taking PBKDF2 can be handed
 *   the PMK       IEEE 802.11-2016 J.4.2's three passphrase-to-PSK vectors
 *                 ("password"/"IEEE", "ThisIsAPassword"/"ThisIsASSID", and
 *                 32 a's over 32 Z's), as hostapd carries them in
 *                 `src/crypto/crypto_module_tests.c`
 *   the PRF       IEEE 802.11-2016 J.3.2's PRF-512 test cases, RFC 2202's
 *                 keys and data under the label "prefix", as hostapd
 *                 carries them in the same file
 *   the handshake aircrack-ng's `test/wpa2.eapol.cap` - a real WPA2-PSK
 *                 CCMP four-way handshake on SSID "Harkonen" with the
 *                 passphrase "12345678", as aircrack-ng's own test cracks
 *                 it. Its four EAPOL-Key frames are below as captured. The
 *                 PMK from the passphrase and the PTK from the addresses
 *                 and nonces of messages 1 and 2 must reproduce the MICs
 *                 the access point and the station put on messages 2, 3
 *                 and 4, and the KEK must unwrap message 3's key data with
 *                 RFC 3394's integrity value intact. Nothing in this file
 *                 or in `wpa.c` could make those agree by accident. The PTK
 *                 itself was also computed with Python's `hashlib` and
 *                 `hmac`, which are not this code, the day this was written
 *   AES-CMAC      RFC 4493 section 4's example 2, as the version 3 MIC
 *   key wrap      RFC 3394 section 4's six vectors, wrapped and unwrapped,
 *                 each unwrap refused once a byte is changed
 *   CCMP          IEEE 802.11-2016 J.6.4 (802.11-2012 M.6.4): the TK, PN
 *                 and plaintext MPDU as hostapd carries them in
 *                 `wlantest/test_vectors.c`, and the encrypted MPDU the
 *                 standard gives for them
 *
 * Built as `test_crypto` is, on BearSSL's SHA-1, HMAC and AES, and run
 * natively (`aes_ct64`) and through Rosetta (AES-NI) when the Makefile
 * builds it both ways.
 */

#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "crypto.h"
#include "../user/kits/crypto/wpa.h"

static int checks, failures;

static void same(const char *what, const uint8_t *got, const uint8_t *want,
                 size_t bytes)
{
    checks++;

    if (memcmp(got, want, bytes) != 0) {
        size_t i;

        failures++;
        printf("FAIL: %s\n  got  ", what);
        for (i = 0; i < bytes; i++) printf("%02x", got[i]);
        printf("\n  want ");
        for (i = 0; i < bytes; i++) printf("%02x", want[i]);
        printf("\n");
    }
}

static void yes(const char *what, int ok)
{
    checks++;
    if (!ok) {
        failures++;
        printf("FAIL: %s\n", what);
    }
}

static size_t unhex(const char *hex, uint8_t *out)
{
    size_t n = 0;

    while (hex[0] && hex[1]) {
        unsigned v;

        sscanf(hex, "%2x", &v);
        out[n++] = (uint8_t)v;
        hex += 2;
    }
    return n;
}

static int all_zero(const uint8_t *p, size_t bytes)
{
    for (size_t i = 0; i < bytes; i++)
        if (p[i]) return 0;
    return 1;
}

/*------------------------------------------------------------------------
 * PBKDF2 and the PMK.
 *----------------------------------------------------------------------*/

static void check_pbkdf2(void)
{
    static const struct {
        const char *p; size_t p_bytes;
        const char *s; size_t s_bytes;
        uint32_t c;
        const char *dk;
    } rfc6070[] = {
        { "password", 8, "salt", 4, 1,
          "0c60c80f961f0e71f3a9b524af6012062fe037a6" },
        { "password", 8, "salt", 4, 2,
          "ea6c014dc72d6f8ccd1ed92ace1d41f0d8de8957" },
        { "password", 8, "salt", 4, 4096,
          "4b007901b765489abead49d926f721d065a429c1" },
        { "passwordPASSWORDpassword", 24,
          "saltSALTsaltSALTsaltSALTsaltSALTsalt", 36, 4096,
          "3d2eec4fe41c849b80c8d83662c0e44a8b291a964cf2f07038" },
        { "pass\0word", 9, "sa\0lt", 5, 4096,
          "56fa6aa75548099dcc37d7f03425e0c3" },
    };

    for (size_t i = 0; i < sizeof rfc6070 / sizeof rfc6070[0]; i++) {
        uint8_t want[32], got[32];
        size_t n = unhex(rfc6070[i].dk, want);
        char what[64];

        pbkdf2_hmac_sha1(rfc6070[i].p, rfc6070[i].p_bytes,
                         rfc6070[i].s, rfc6070[i].s_bytes,
                         rfc6070[i].c, got, n);
        snprintf(what, sizeof what, "PBKDF2-HMAC-SHA1, RFC 6070 vector %zu", i + 1);
        same(what, got, want, n);
    }
}

static void check_pmk(void)
{
    static const struct {
        const char *passphrase, *ssid, *psk;
    } annex[] = {
        { "password", "IEEE",
          "f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e" },
        { "ThisIsAPassword", "ThisIsASSID",
          "0dc0d6eb90555ed6419756b9a15ec3e3209b63df707dd508d14581f8982721af" },
        { "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "ZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ",
          "becb93866bb8c3832cb777c2f559807c8c59afcb6eae734885001300a981cc62" },
    };
    uint8_t pmk[32];

    for (size_t i = 0; i < sizeof annex / sizeof annex[0]; i++) {
        uint8_t want[32];
        char what[64];

        unhex(annex[i].psk, want);
        snprintf(what, sizeof what, "PMK, 802.11 J.4 vector %zu", i + 1);
        yes(what, wpa_pmk(annex[i].passphrase, strlen(annex[i].passphrase),
                          (const uint8_t *)annex[i].ssid, strlen(annex[i].ssid),
                          pmk) == 0);
        same(what, pmk, want, 32);
    }

    /* What the PMK does not take: a passphrase of 7 or 64 bytes, an SSID of
     * none or 33. */
    yes("PMK refuses a 7-byte passphrase",
        wpa_pmk("1234567", 7, (const uint8_t *)"x", 1, pmk) == -1);
    yes("PMK refuses a 64-byte passphrase",
        wpa_pmk("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", 64,
                (const uint8_t *)"x", 1, pmk) == -1);
    yes("PMK refuses an empty SSID",
        wpa_pmk("12345678", 8, (const uint8_t *)"", 0, pmk) == -1);
    yes("PMK refuses a 33-byte SSID",
        wpa_pmk("12345678", 8, (const uint8_t *)"ZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ", 33,
                pmk) == -1);
}

/*------------------------------------------------------------------------
 * The PRF.
 *----------------------------------------------------------------------*/

static void check_prf(void)
{
    uint8_t key[20], data[50], got[64], want[64];

    memset(key, 0x0b, 20);
    unhex("bcd4c650b30b9684951829e0d75f9d54b862175ed9f00606e17d8da35402ffee"
          "75df78c3d31e0f889f012120c0862beb67753e7439ae242edb8373698356cf5a", want);
    wpa_prf_sha1(key, 20, "prefix", "Hi There", 8, got, 64);
    same("PRF-512, 802.11 J.3 test case 1", got, want, 64);

    unhex("51f4de5b33f249adf81aeb713a3c20f4fe631446fabdfa58244759ae58ef9009"
          "a99abf4eac2ca5fa87e692c440eb40023e7babb206d61de7b92f41529092b8fc", want);
    wpa_prf_sha1("Jefe", 4, "prefix", "what do ya want for nothing?", 28, got, 64);
    same("PRF-512, 802.11 J.3 test case 2", got, want, 64);

    memset(key, 0xaa, 20);
    memset(data, 0xdd, 50);
    unhex("e1ac546ec4cb636f9976487be5c86be17a0252ca5d8d8df12cfb0473525249ce"
          "9dd8d177ead710bc9b590547239107aef7b4abd43d87f0a68f1cbd9e2b6f7607", want);
    wpa_prf_sha1(key, 20, "prefix", data, 50, got, 64);
    same("PRF-512, 802.11 J.3 test case 3", got, want, 64);

    /* A shorter output is the longer one's beginning: PRF-384 of case 3. */
    {
        uint8_t short_out[48];

        wpa_prf_sha1(key, 20, "prefix", data, 50, short_out, 48);
        same("PRF-384 is PRF-512's first 48 bytes", short_out, want, 48);
    }
}

/*------------------------------------------------------------------------
 * A real four-way handshake: aircrack-ng's `test/wpa2.eapol.cap`.
 *
 * The access point (AA) is 00:14:6c:7e:40:80 and the station (SPA)
 * 00:13:46:fe:32:0c. Each frame is the EAPOL PDU as captured, from the
 * EAPOL version byte to the end of the key data.
 *----------------------------------------------------------------------*/

static const char eapol1[] =
    "0103005f02008a00100000000000000001225854b0444de3af06d1492b852984"
    "f04cf6274c0e3218b8681756864db7a055000000000000000000000000000000"
    "0000000000000000000000000000000000000000000000000000000000000000"
    "000000";
static const char eapol2[] =
    "0103007502010a0010000000000000000159168bc3a5df18d71efb6423f34008"
    "8dab9e1ba2bbc58659e07b3764b0de8570000000000000000000000000000000"
    "0000000000000000000000000000000000d5355382b8a9b806dcaf99cdaf564e"
    "b6001630140100000fac040100000fac040100000fac020100";
static const char eapol3[] =
    "010300970213ca00100000000000000002225854b0444de3af06d1492b852984"
    "f04cf6274c0e3218b8681756864db7a055192eeef7fd968ec80aee3dfb875e82"
    "22370000000000000000000000000000001e228672d2dee930714f688c574602"
    "8d00383ca9185462eca4ab7ff51cd3a3e6179a8391f5ad824c9e09763794c680"
    "902ad3bf0703452fbb7c1f5f1ee9f5bbd388ae559e78d27e6b121f";
static const char eapol4[] =
    "0103005f02030a00100000000000000002000000000000000000000000000000"
    "0000000000000000000000000000000000000000000000000000000000000000"
    "00000000000000000000000000000000009dc81ca6c4c729648de7f00b436335"
    "c80000";

/* The PTK of that handshake, as Python's `hashlib` and `hmac` compute it
 * from the same PMK, addresses and nonces. */
static const char handshake_ptk[] =
    "ea0e404633c802450302868ccaa749de5cba5abcb267e2de"
    "1d5e21e57accd5079b31e9ff220e132ae4f6ed9ef1acc885";

static void check_handshake(void)
{
    static const uint8_t aa[6]  = { 0x00, 0x14, 0x6c, 0x7e, 0x40, 0x80 };
    static const uint8_t spa[6] = { 0x00, 0x13, 0x46, 0xfe, 0x32, 0x0c };
    uint8_t m1[256], m2[256], m3[256], m4[256];
    size_t n1 = unhex(eapol1, m1), n2 = unhex(eapol2, m2);
    size_t n3 = unhex(eapol3, m3), n4 = unhex(eapol4, m4);
    uint8_t pmk[32], ptk[WPA_PTK_CCMP_BYTES], want_ptk[WPA_PTK_CCMP_BYTES];
    uint8_t mic[16], keydata[64], gtk_plain[64];
    size_t keydata_bytes;

    yes("handshake frames are whole", n1 == 99 && n2 == 121 && n3 == 155 && n4 == 99);

    yes("handshake PMK", wpa_pmk("12345678", 8, (const uint8_t *)"Harkonen", 8, pmk) == 0);
    {
        uint8_t want_pmk[32];

        unhex("ee51883793a6f68e9615fe73c80a3aa6f2dd0ea537bce627b929183cc6e57925", want_pmk);
        same("handshake PMK, as Python's hashlib computes it", pmk, want_pmk, 32);
    }

    /* ANonce is message 1's Key Nonce, SNonce message 2's, at byte 17. */
    wpa_ptk(pmk, aa, spa, m1 + 17, m2 + 17, ptk, sizeof ptk);
    unhex(handshake_ptk, want_ptk);
    same("handshake PTK, as Python computes it", ptk, want_ptk, sizeof ptk);

    /* The order of the arguments is not what decides the order of the
     * data: the station's side computes the same PTK. */
    {
        uint8_t other[WPA_PTK_CCMP_BYTES];

        wpa_ptk(pmk, spa, aa, m2 + 17, m1 + 17, other, sizeof other);
        same("PTK is the same from either side", other, ptk, sizeof ptk);
    }

    /* The three MICs as captured: the station's on 2 and 4, the access
     * point's on 3. */
    yes("message 2's MIC", wpa_eapol_mic_check(wpa_ptk_kck(ptk), m2, n2) == 0);
    yes("message 3's MIC", wpa_eapol_mic_check(wpa_ptk_kck(ptk), m3, n3) == 0);
    yes("message 4's MIC", wpa_eapol_mic_check(wpa_ptk_kck(ptk), m4, n4) == 0);

    /* The MIC computed in pieces is the MIC of the frame with its field
     * zeroed, through the plain HMAC-SHA1-128. */
    {
        uint8_t copy[256], whole[16];

        memcpy(copy, m2, n2);
        memset(copy + WPA_EAPOL_MIC_OFFSET, 0, 16);
        wpa_mic_sha1(wpa_ptk_kck(ptk), copy, n2, whole);
        yes("version 2 MIC", wpa_eapol_mic(wpa_ptk_kck(ptk), m2, n2, mic) == 0);
        same("version 2 MIC in pieces is the MIC of the zeroed frame", mic, whole, 16);
        same("version 2 MIC is message 2's", mic, m2 + WPA_EAPOL_MIC_OFFSET, 16);
    }

    /* Controls: a byte changed anywhere, a MIC bit flipped, a wrong
     * passphrase, a frame cut short. */
    {
        uint8_t bad[256], wrong_pmk[32], wrong_ptk[WPA_PTK_CCMP_BYTES];

        memcpy(bad, m2, n2);
        bad[n2 - 1] ^= 0x01;
        yes("message 2 with its last byte changed is refused",
            wpa_eapol_mic_check(wpa_ptk_kck(ptk), bad, n2) == -1);

        memcpy(bad, m3, n3);
        bad[WPA_EAPOL_MIC_OFFSET + 15] ^= 0x80;
        yes("message 3 with a MIC bit flipped is refused",
            wpa_eapol_mic_check(wpa_ptk_kck(ptk), bad, n3) == -1);

        wpa_pmk("12345679", 8, (const uint8_t *)"Harkonen", 8, wrong_pmk);
        wpa_ptk(wrong_pmk, aa, spa, m1 + 17, m2 + 17, wrong_ptk, sizeof wrong_ptk);
        yes("message 2 under the wrong passphrase is refused",
            wpa_eapol_mic_check(wpa_ptk_kck(wrong_ptk), m2, n2) == -1);

        yes("a frame shorter than an EAPOL-Key frame is refused",
            wpa_eapol_mic_check(wpa_ptk_kck(ptk), m2, WPA_EAPOL_MIN_BYTES - 1) == -1);

        memcpy(bad, m2, n2);
        bad[6] = (uint8_t)((bad[6] & ~7) | 1);      /* version 1, HMAC-MD5 */
        yes("key descriptor version 1 is not taken",
            wpa_eapol_mic(wpa_ptk_kck(ptk), bad, n2, mic) == -1);
    }

    /* Message 3's key data, wrapped under the KEK: 56 bytes, 48 inside,
     * which hold the access point's RSN element and the GTK's KDE. */
    keydata_bytes = (size_t)m3[97] << 8 | m3[98];
    yes("message 3 carries 56 bytes of key data", keydata_bytes == 56 && 99 + keydata_bytes == n3);
    memcpy(keydata, m3 + 99, keydata_bytes);
    yes("message 3's key data unwraps under the KEK",
        aes_key_unwrap(wpa_ptk_kek(ptk), 16, keydata, keydata_bytes, gtk_plain) == 0);
    yes("message 3's key data opens with an RSN element (0x30)", gtk_plain[0] == 0x30);
    {
        size_t rsn = 2 + gtk_plain[1];
        static const uint8_t gtk_kde[6] = { 0xdd, 0x16, 0x00, 0x0f, 0xac, 0x01 };

        yes("message 3's key data has a GTK KDE after the RSN element",
            rsn + 6 <= 48 && memcmp(gtk_plain + rsn, gtk_kde, 6) == 0);
    }

    keydata[20] ^= 0x04;
    yes("message 3's key data changed is refused",
        aes_key_unwrap(wpa_ptk_kek(ptk), 16, keydata, keydata_bytes, gtk_plain) == -1);
    yes("and what it unwrapped is zeroed", all_zero(gtk_plain, keydata_bytes - 8));
}

/*------------------------------------------------------------------------
 * The version 3 MIC, AES-128-CMAC.
 *----------------------------------------------------------------------*/

static void check_mic_cmac(void)
{
    uint8_t key[16], msg[16], want[16], got[16];
    uint8_t frame[121], copy[121], whole[16];

    unhex("2b7e151628aed2a6abf7158809cf4f3c", key);
    unhex("6bc1bee22e409f96e93d7e117393172a", msg);
    unhex("070a16b46b4d4144f79bdd9dd04a287c", want);
    wpa_mic_cmac(key, msg, 16, got);
    same("version 3 MIC, RFC 4493 example 2", got, want, 16);

    /* A version 3 EAPOL-Key frame: message 2 above with its Key
     * Information's version changed to 3. Its MIC in pieces must be the
     * CMAC of the frame with the field zeroed, and checking must accept it
     * once it is put in and refuse it with a bit changed. */
    unhex(eapol2, frame);
    frame[6] = (uint8_t)((frame[6] & ~7) | 3);
    memcpy(copy, frame, sizeof frame);
    memset(copy + WPA_EAPOL_MIC_OFFSET, 0, 16);
    wpa_mic_cmac(key, copy, sizeof copy, whole);
    yes("version 3 MIC", wpa_eapol_mic(key, frame, sizeof frame, got) == 0);
    same("version 3 MIC in pieces is the CMAC of the zeroed frame", got, whole, 16);
    memcpy(frame + WPA_EAPOL_MIC_OFFSET, got, 16);
    yes("version 3 MIC checks", wpa_eapol_mic_check(key, frame, sizeof frame) == 0);
    frame[40] ^= 1;
    yes("version 3 MIC with a byte changed is refused",
        wpa_eapol_mic_check(key, frame, sizeof frame) == -1);
}

/*------------------------------------------------------------------------
 * AES key wrap, RFC 3394 section 4.
 *----------------------------------------------------------------------*/

static void check_key_wrap(void)
{
    static const char kek128[] = "000102030405060708090a0b0c0d0e0f";
    static const char kek192[] = "000102030405060708090a0b0c0d0e0f1011121314151617";
    static const char kek256[] =
        "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f";
    static const struct {
        const char *kek, *plain, *wrapped;
    } rfc3394[] = {
        { kek128, "00112233445566778899aabbccddeeff",
          "1fa68b0a8112b447aef34bd8fb5a7b829d3e862371d2cfe5" },
        { kek192, "00112233445566778899aabbccddeeff",
          "96778b25ae6ca435f92b5b97c050aed2468ab8a17ad84e5d" },
        { kek256, "00112233445566778899aabbccddeeff",
          "64e8c3f9ce0f5ba263e9777905818a2a93c8191e7d6e8ae7" },
        { kek192, "00112233445566778899aabbccddeeff0001020304050607",
          "031d33264e15d33268f24ec260743edce1c6c7ddee725a936ba814915c6762d2" },
        { kek256, "00112233445566778899aabbccddeeff0001020304050607",
          "a8f9bc1612c68b3ff6e6f4fbe30e71e4769c8b80a32cb8958cd5d17d6b254da1" },
        { kek256, "00112233445566778899aabbccddeeff000102030405060708090a0b0c0d0e0f",
          "28c9f404c4b810f4cbccb35cfb87f8263f5786e2d80ed326cbc7f0e71a99f43b"
          "fb988b9b7a02dd21" },
    };

    for (size_t i = 0; i < sizeof rfc3394 / sizeof rfc3394[0]; i++) {
        uint8_t kek[32], plain[32], wrapped[40], got[40];
        size_t kn = unhex(rfc3394[i].kek, kek);
        size_t pn = unhex(rfc3394[i].plain, plain);
        size_t wn = unhex(rfc3394[i].wrapped, wrapped);
        char what[80];

        snprintf(what, sizeof what, "AES key wrap, RFC 3394 4.%zu", i + 1);
        yes(what, wn == pn + 8 && aes_key_wrap(kek, kn, plain, pn, got) == 0);
        same(what, got, wrapped, wn);

        snprintf(what, sizeof what, "AES key unwrap, RFC 3394 4.%zu", i + 1);
        yes(what, aes_key_unwrap(kek, kn, wrapped, wn, got) == 0);
        same(what, got, plain, pn);

        /* Each byte changed in turn, and each time refused and zeroed. */
        for (size_t b = 0; b < wn; b++) {
            uint8_t bad[40];

            memcpy(bad, wrapped, wn);
            bad[b] ^= (uint8_t)(1u << (b % 8));
            memset(got, 0x55, sizeof got);
            snprintf(what, sizeof what,
                     "AES key unwrap, RFC 3394 4.%zu with byte %zu changed", i + 1, b);
            yes(what, aes_key_unwrap(kek, kn, bad, wn, got) == -1 &&
                      all_zero(got, wn - 8));
        }

        /* And under a KEK one bit away. */
        kek[kn - 1] ^= 1;
        snprintf(what, sizeof what, "AES key unwrap, RFC 3394 4.%zu under a wrong KEK", i + 1);
        yes(what, aes_key_unwrap(kek, kn, wrapped, wn, got) == -1);
    }

    /* What the door does not take. */
    {
        uint8_t k[32] = { 0 }, in[40] = { 0 }, out[48];

        yes("key wrap refuses a 20-byte KEK", aes_key_wrap(k, 20, in, 16, out) == -1);
        yes("key wrap refuses 8 bytes", aes_key_wrap(k, 16, in, 8, out) == -1);
        yes("key wrap refuses 20 bytes", aes_key_wrap(k, 16, in, 20, out) == -1);
        yes("key unwrap refuses 16 bytes", aes_key_unwrap(k, 16, in, 16, out) == -1);
        yes("key unwrap refuses 30 bytes", aes_key_unwrap(k, 16, in, 30, out) == -1);
        yes("key unwrap refuses a 15-byte KEK", aes_key_unwrap(k, 15, in, 24, out) == -1);
    }
}

/*------------------------------------------------------------------------
 * CCMP, 802.11-2016 J.6.4.
 *----------------------------------------------------------------------*/

static void check_ccmp(void)
{
    uint8_t tk[16], plain[64], want[64], frame[96];
    size_t plain_bytes, want_bytes;
    uint64_t pn = 0;
    long n;

    unhex("c97c1f67ce371185514a8a19f2bdd52f", tk);
    /* The plaintext MPDU: a 24-byte header, then 20 bytes of data. */
    plain_bytes = unhex("0848c32c0fd2e128a57c5030f1844408abaea5b8fcba8033"
                        "f8ba1a55d02f85ae967bb62fb6cda8eb7e78a050", plain);
    /* The encrypted MPDU without its FCS: the header, the CCMP header for
     * PN 0xB5039776E70C and key 0, the data, and the MIC. */
    want_bytes = unhex("0848c32c0fd2e128a57c5030f1844408abaea5b8fcba8033"
                       "0ce70020769703b5"
                       "f3d0a2fe9a3dbf2342a643e43246e80c3c04d019"
                       "7845ce0b16f97623", want);

    memcpy(frame, plain, 24);
    memcpy(frame + 32, plain + 24, plain_bytes - 24);
    n = wpa_ccmp_seal(tk, frame, plain_bytes - 24, 0xB5039776E70CULL, 0);
    yes("CCMP seal, 802.11 J.6.4: the length", n == (long)want_bytes);
    same("CCMP seal, 802.11 J.6.4", frame, want, want_bytes);

    n = wpa_ccmp_open(tk, frame, want_bytes, &pn);
    yes("CCMP open, 802.11 J.6.4", n == (long)(plain_bytes - 24));
    yes("CCMP open, 802.11 J.6.4: the PN", pn == 0xB5039776E70CULL);
    same("CCMP open, 802.11 J.6.4: the data", frame + 32, plain + 24, plain_bytes - 24);

    /* A changed byte in the header (it is in the AAD), in the data, or in
     * the MIC is refused, and the data is zeroed. Retry is masked out of
     * the AAD, so a retransmission still opens. */
    {
        static const size_t at[] = { 4, 10, 16, 22, 32, 45, 51 };

        for (size_t i = 0; i < sizeof at / sizeof at[0]; i++) {
            char what[64];

            memcpy(frame, want, want_bytes);
            frame[at[i]] ^= 0x01;
            snprintf(what, sizeof what, "CCMP open refuses byte %zu changed", at[i]);
            yes(what, wpa_ccmp_open(tk, frame, want_bytes, &pn) == -1 &&
                      all_zero(frame + 32, plain_bytes - 24));
        }

        memcpy(frame, want, want_bytes);
        frame[22] ^= 0x10;              /* the sequence number */
        yes("CCMP open takes a frame whose sequence number changed",
            wpa_ccmp_open(tk, frame, want_bytes, &pn) == (long)(plain_bytes - 24));

        memcpy(frame, want, want_bytes);
        frame[1] ^= 0x08;               /* Retry */
        yes("CCMP open takes a retransmission", wpa_ccmp_open(tk, frame, want_bytes, &pn) ==
                                                (long)(plain_bytes - 24));

        memcpy(frame, want, want_bytes);
        frame[27] &= (uint8_t)~0x20;    /* no Extended IV */
        yes("CCMP open refuses a header without Extended IV",
            wpa_ccmp_open(tk, frame, want_bytes, &pn) == -1);

        yes("CCMP open refuses a frame too short", wpa_ccmp_open(tk, want, 24 + 15, &pn) == -1);
    }

    /* A QoS data frame between two access points - four addresses and
     * QoS Control, a 32-byte header - sealed and opened again, with its TID
     * in the nonce: a different TID must not open it. */
    {
        uint8_t qos[128], orig[128];
        size_t hdr;
        static const char data[] = "a QoS frame over a wireless distribution system";
        size_t dn = sizeof data - 1;

        memset(qos, 0, sizeof qos);
        qos[0] = 0x88;                  /* QoS data */
        qos[1] = 0x03;                  /* to DS and from DS */
        for (int i = 4; i < 30; i++) qos[i] = (uint8_t)(i * 7);
        qos[30] = 0x05;                 /* TID 5 */
        hdr = wpa_80211_header_bytes(qos);
        yes("a four-address QoS header is 32 bytes", hdr == 32);
        memcpy(qos + hdr + 8, data, dn);
        memcpy(orig, qos, sizeof qos);

        n = wpa_ccmp_seal(tk, qos, dn, 0x0000123456789aULL, 2);
        yes("CCMP seals a QoS frame", n == (long)(hdr + 16 + dn));
        yes("and its data is no longer the plaintext", memcmp(qos + hdr + 8, data, dn) != 0);
        yes("and its key ID is 2", (qos[hdr + 3] >> 6) == 2);

        memcpy(orig, qos, sizeof qos);
        yes("CCMP opens a QoS frame", wpa_ccmp_open(tk, qos, (size_t)n, &pn) == (long)dn &&
                                      pn == 0x0000123456789aULL &&
                                      memcmp(qos + hdr + 8, data, dn) == 0);

        memcpy(qos, orig, sizeof qos);
        qos[30] = 0x06;
        yes("CCMP refuses a QoS frame with its TID changed",
            wpa_ccmp_open(tk, qos, (size_t)n, &pn) == -1);

        memcpy(qos, orig, sizeof qos);
        qos[30] |= 0x20;                /* an EOSP bit, masked out of the AAD */
        yes("CCMP opens a QoS frame whose QoS Control's other bits changed",
            wpa_ccmp_open(tk, qos, (size_t)n, &pn) == (long)dn);
    }
}

int main(void)
{
    check_pbkdf2();
    check_pmk();
    check_prf();
    check_handshake();
    check_mic_cmac();
    check_key_wrap();
    check_ccmp();

    if (failures) {
        printf("FAIL: %d of %d checks on WPA2's cryptography\n", failures, checks);
        return 1;
    }

    printf("PASS: %d checks on WPA2's cryptography (PBKDF2-HMAC-SHA1, the PMK, "
           "the 802.11 PRF, a captured four-way handshake's PTK, MICs and key "
           "data, the AES-CMAC MIC, RFC 3394 key wrap, CCMP)\n", checks);
    return 0;
}
