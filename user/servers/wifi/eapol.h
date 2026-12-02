/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SERVERS_WIFI_EAPOL_H
#define KOSMOS_SERVERS_WIFI_EAPOL_H

/*
 * **EAPOL-Key frames and the supplicant's half of WPA2's handshakes**
 * (`release1.md` R1-3, W4): the four-way handshake that turns the
 * passphrase's PMK into this association's keys, and the group key
 * handshake an access point uses to hand out a new group key later.
 *
 * Section numbers are IEEE Std 802.11-2020's: 12.7.2 for the EAPOL-Key
 * frame, 12.7.6 for the four-way handshake, 12.7.7 for the group key
 * handshake, 12.7.1.3 for the pairwise key hierarchy. The frame starts at
 * the 802.1X header (IEEE 802.1X-2010, 11.3): what follows the LLC/SNAP
 * header and its ethertype 888E in a data frame.
 *
 * **No cryptography in here.** The PRF, the MICs and AES key unwrap live
 * in the Crypto Kit (`user/kits/crypto/wpa.h`), and are handed in as a
 * `struct wpa_crypto` - so this file is the protocol's order and checks,
 * and the host test can play an access point with simple fakes in their
 * place. No hardware, no system calls and no allocation.
 *
 * Only CCMP as the pairwise cipher, so the PTK is 48 bytes: KCK, KEK and
 * TK, 16 each. The group cipher may be CCMP or TKIP; the GTK's length says
 * which.
 */

#include <stdbool.h>
#include <stdint.h>

/* 802.1X packet types (802.1X-2010 11.3.2) and the RSN key descriptor. */
#define EAPOL_TYPE_KEY        3u
#define EAPOL_DESCRIPTOR_RSN  2u

/* Key Information (12.7.2, figure 12-33). */
#define EAPOL_INFO_VERSION    0x0007u   /* the descriptor version, below */
#define EAPOL_INFO_PAIRWISE   0x0008u
#define EAPOL_INFO_INSTALL    0x0040u
#define EAPOL_INFO_ACK        0x0080u
#define EAPOL_INFO_MIC        0x0100u
#define EAPOL_INFO_SECURE     0x0200u
#define EAPOL_INFO_ERROR      0x0400u
#define EAPOL_INFO_REQUEST    0x0800u
#define EAPOL_INFO_ENCRYPTED  0x1000u

/* Descriptor versions: which MIC and which key wrap. */
#define EAPOL_VERSION_SHA1    2u        /* HMAC-SHA1-128, AES key wrap */
#define EAPOL_VERSION_CMAC    3u        /* AES-128-CMAC, AES key wrap */

/* The fixed part: 802.1X header 4, then descriptor type 1, information 2,
 * key length 2, replay counter 8, nonce 32, IV 16, RSC 8, reserved 8, MIC
 * 16, key data length 2. */
#define EAPOL_HEADER          4u
#define EAPOL_KEY_FIXED      95u
#define EAPOL_MIC_OFFSET     (EAPOL_HEADER + 77u)
#define EAPOL_NONCE          32u
#define EAPOL_MIC            16u

/* The largest frame read or built. Key data is an RSN element, a GTK and
 * perhaps an IGTK, wrapped: well under this. */
#define EAPOL_FRAME_MAX     512u

#define EAPOL_PMK            32u
#define EAPOL_PTK            48u        /* KCK 16 | KEK 16 | TK 16 */
#define EAPOL_GTK_MAX        32u

/*
 * **The Crypto Kit's operations the handshakes need.** Each says what
 * 802.11 calls it:
 *
 *   - `ptk`: the PTK from the PMK, the two addresses and the two nonces,
 *     12.7.1.3 - PRF-384 over "Pairwise key expansion" for PSK (SHA-1),
 *     or the SHA-256 KDF for PSK-SHA256 when `sha256` is set. The order of
 *     the addresses and nonces is the PRF's business (min, then max), so
 *     the caller passes them as authenticator and supplicant;
 *   - `mic_sha1`: HMAC-SHA1 over `data` with the KCK, the first 16 bytes
 *     (12.7.2, descriptor version 2);
 *   - `mic_cmac`: AES-128-CMAC over `data` with the KCK (version 3);
 *   - `unwrap`: AES key unwrap, RFC 3394, with the KEK. `in_length` is a
 *     multiple of 8 and at least 24; `out` gets `in_length - 8` bytes.
 *     False when the integrity check fails.
 *
 * The four of them are `wpa_ptk`, `wpa_mic_sha1`, `wpa_mic_cmac` and
 * `aes_key_unwrap` in the Crypto Kit; `wifid` points these at them, or at
 * thin adapters where a signature differs.
 */
struct wpa_crypto {
    void (*ptk)(const uint8_t pmk[EAPOL_PMK], const uint8_t aa[6],
                const uint8_t spa[6], const uint8_t anonce[EAPOL_NONCE],
                const uint8_t snonce[EAPOL_NONCE], bool sha256,
                uint8_t ptk[EAPOL_PTK]);
    void (*mic_sha1)(const uint8_t kck[16], const uint8_t *data,
                     unsigned length, uint8_t mic[EAPOL_MIC]);
    void (*mic_cmac)(const uint8_t kck[16], const uint8_t *data,
                     unsigned length, uint8_t mic[EAPOL_MIC]);
    bool (*unwrap)(const uint8_t kek[16], const uint8_t *in,
                   unsigned in_length, uint8_t *out);
};

/* What a reader or a handshake step returns: a step's outcome, or why it
 * refused. */
#define EAPOL_OK              0
#define EAPOL_ESHORT         -1   /* shorter than its fields say */
#define EAPOL_EMALFORMED     -2   /* a field holds what it cannot */
#define EAPOL_ETYPE          -3   /* not an EAPOL-Key frame of RSN's */
#define EAPOL_EREPLAY        -4   /* replay counter not newer: dropped */
#define EAPOL_EMIC           -5   /* the MIC is wrong */
#define EAPOL_EANONCE        -6   /* message 3's ANonce is not message 1's */
#define EAPOL_EIE            -7   /* message 3's RSN element differs */
#define EAPOL_EUNWRAP        -8   /* the key data's integrity check failed */
#define EAPOL_ENOGTK         -9   /* no GTK in the key data */
#define EAPOL_ESTATE        -10   /* a message out of its order */
#define EAPOL_EROOM         -11   /* the reply does not fit */

/* A frame read: its fields, and the key data pointing into it. */
struct eapol_key {
    uint8_t        version;      /* 802.1X's protocol version */
    uint16_t       body_length;
    uint8_t        descriptor;
    uint16_t       info;
    uint16_t       key_length;
    uint64_t       replay;
    uint8_t        nonce[EAPOL_NONCE];
    uint8_t        iv[16];
    uint8_t        rsc[8];
    uint8_t        mic[EAPOL_MIC];
    uint16_t       data_length;
    const uint8_t *data;
    unsigned       length;       /* the frame's, header and body */
};

/* Reads an EAPOL-Key frame of the RSN descriptor. Bytes after the 802.1X
 * body's end are padding the link added and are ignored. */
int eapol_parse_key(const uint8_t *frame, unsigned length,
                    struct eapol_key *out);

/*
 * Builds one, with the MIC field zero: the caller computes the MIC over
 * the whole frame and writes it at `EAPOL_MIC_OFFSET`. The bytes written,
 * or 0 when they do not fit.
 */
unsigned eapol_build_key(uint8_t *out, unsigned room, uint16_t info,
                         uint16_t key_length, uint64_t replay,
                         const uint8_t nonce[EAPOL_NONCE],
                         const uint8_t rsc[8],
                         const uint8_t *data, unsigned data_length);

/*
 * **The KDEs in key data** (12.7.2, table 12-8): the GTK, and the RSN
 * element that message 3 repeats. After unwrapping, key data may end in
 * padding, 0xDD followed by zeros.
 */
struct eapol_kdes {
    const uint8_t *rsn;          /* the first RSN element, whole */
    unsigned       rsn_length;
    bool           gtk;
    uint8_t        gtk_index;    /* 0 to 3 */
    bool           gtk_tx;
    const uint8_t *gtk_key;
    unsigned       gtk_length;
};

int eapol_parse_kdes(const uint8_t *data, unsigned length,
                     struct eapol_kdes *out);

/*
 * **The supplicant.** One per association, started with what the
 * association agreed: the PMK, the access point's address and the
 * station's, the AKM, the station's RSN element (what its association
 * request carried, which message 2 repeats) and the access point's (what
 * its beacon carried, which message 3 must repeat).
 *
 * Replay counters (12.7.2): a frame whose counter is not newer than the
 * last one whose MIC was good is dropped. Message 1 has no MIC, so it is
 * answered without moving the counter, and a message 1 sent again starts
 * the handshake again with its new ANonce.
 *
 * A key is handed out to install once. Message 3 sent again, or a group
 * key the access point sends twice, is answered and not installed again:
 * putting a key back resets its packet number, which is the key
 * reinstallation attack (KRACK, 2017).
 */
struct eapol_supplicant {
    const struct wpa_crypto *crypto;
    uint8_t  pmk[EAPOL_PMK];
    uint8_t  aa[6];
    uint8_t  spa[6];
    uint32_t akm;
    uint8_t  own_rsn[257];
    unsigned own_rsn_length;
    uint8_t  ap_rsn[257];
    unsigned ap_rsn_length;

    uint64_t replay;
    bool     replay_set;

    bool     have_anonce;
    uint8_t  anonce[EAPOL_NONCE];
    uint8_t  snonce[EAPOL_NONCE];
    uint8_t  tptk[EAPOL_PTK];     /* derived at message 1 */
    uint8_t  ptk[EAPOL_PTK];      /* the TPTK, once message 3's MIC is good */
    bool     ptk_installed;
    uint8_t  gtk[EAPOL_GTK_MAX];
    unsigned gtk_length;
    uint8_t  gtk_index;
    bool     gtk_installed;
};

/* False when the AKM is not PSK or PSK-SHA256 or an element does not fit. */
bool eapol_supplicant_start(struct eapol_supplicant *s,
                            const struct wpa_crypto *crypto,
                            const uint8_t pmk[EAPOL_PMK],
                            const uint8_t aa[6], const uint8_t spa[6],
                            uint32_t akm,
                            const uint8_t *own_rsn, unsigned own_rsn_length,
                            const uint8_t *ap_rsn, unsigned ap_rsn_length);

/* What a step asks the caller to install. */
struct eapol_install {
    bool     pairwise;
    uint8_t  tk[16];
    bool     group;
    uint8_t  gtk[EAPOL_GTK_MAX];
    unsigned gtk_length;
    uint8_t  gtk_index;
    uint8_t  rsc[8];             /* the group key's receive counter */
};

/* What a step did, when it returns EAPOL_OK. */
#define EAPOL_SENT_MSG2        1  /* answered message 1 */
#define EAPOL_SENT_MSG4        2  /* answered message 3: pairwise done */
#define EAPOL_SENT_GROUP2      3  /* answered a group key message 1 */

/*
 * A frame from the access point. `snonce` is 32 fresh random bytes from
 * the caller, used only when the frame is a message 1. The reply, when
 * there is one, is written to `reply` - an EAPOL frame from its 802.1X
 * header, to be sent to the access point with ethertype 888E - and
 * `*what` says which step it was. Keys to install are in `*install`, to be
 * installed after the reply is sent: message 4 goes out under the old
 * keys, which is none.
 */
int eapol_supplicant_receive(struct eapol_supplicant *s,
                             const uint8_t *frame, unsigned length,
                             const uint8_t snonce[EAPOL_NONCE],
                             uint8_t *reply, unsigned room,
                             unsigned *reply_length, int *what,
                             struct eapol_install *install);

#endif /* KOSMOS_SERVERS_WIFI_EAPOL_H */
