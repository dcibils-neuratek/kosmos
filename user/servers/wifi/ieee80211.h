/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SERVERS_WIFI_IEEE80211_H
#define KOSMOS_SERVERS_WIFI_IEEE80211_H

/*
 * **802.11's frames, read and built** (`release1.md` R1-3, W3): what a
 * station hears from access points - beacons and probe responses with the
 * network's name, channel and security in them, the answers to
 * authentication and association, and being sent away - and the few frames
 * a station sends of its own.
 *
 * And the one conversion every data frame goes through: an 802.11 data
 * frame with its LLC/SNAP header turned into an Ethernet II frame and back.
 * The driver does it, so `net.c` reads Wi-Fi exactly as it reads `e1000`'s
 * card, and no data frame ever reaches `wifid`.
 *
 * Section numbers are IEEE Std 802.11-2020's: 9.2 for the frame format, 9.3
 * for the frame bodies, 9.4 for the fields and elements in them, 9.4.2.24
 * for the RSN element. LLC/SNAP is RFC 1042.
 *
 * Every reader is given a buffer and its length and reads nothing past it:
 * a length in a frame is a claim made by whoever sent it, and anything on
 * the channel can send. A frame cut short or with an element longer than
 * what is left is refused whole. No hardware, no system calls and no
 * allocation, so `tools/test_ieee80211.c` holds it on the Mac.
 */

#include <stdbool.h>
#include <stdint.h>

/* What a reader returns: 0, or why it refused. */
#define IEEE80211_OK          0
#define IEEE80211_ESHORT     -1   /* shorter than its fields say */
#define IEEE80211_EMALFORMED -2   /* a field holds what it cannot */
#define IEEE80211_ETYPE      -3   /* a frame of another type or kind */
#define IEEE80211_EROOM      -4   /* the caller's buffer is too small */

/* Frame types and the management subtypes (9.2.4.1.3). */
#define IEEE80211_TYPE_MGMT   0u
#define IEEE80211_TYPE_CTRL   1u
#define IEEE80211_TYPE_DATA   2u

#define IEEE80211_ASSOC_REQ   0u
#define IEEE80211_ASSOC_RESP  1u
#define IEEE80211_PROBE_REQ   4u
#define IEEE80211_PROBE_RESP  5u
#define IEEE80211_BEACON      8u
#define IEEE80211_DISASSOC   10u
#define IEEE80211_AUTH       11u
#define IEEE80211_DEAUTH     12u

/* The frame control's second byte (9.2.4.1). */
#define IEEE80211_FC_TO_DS     0x01u
#define IEEE80211_FC_FROM_DS   0x02u
#define IEEE80211_FC_MORE_FRAG 0x04u
#define IEEE80211_FC_RETRY     0x08u
#define IEEE80211_FC_PROTECTED 0x40u
#define IEEE80211_FC_ORDER     0x80u

/* Capability Information (9.4.1.4). */
#define IEEE80211_CAP_ESS            0x0001u
#define IEEE80211_CAP_IBSS           0x0002u
#define IEEE80211_CAP_PRIVACY        0x0010u
#define IEEE80211_CAP_SHORT_PREAMBLE 0x0020u
#define IEEE80211_CAP_SHORT_SLOT     0x0400u

/* Element IDs (9.4.2.1). */
#define IEEE80211_EID_SSID       0u
#define IEEE80211_EID_RATES      1u
#define IEEE80211_EID_DS         3u
#define IEEE80211_EID_TIM        5u
#define IEEE80211_EID_HT_CAP    45u
#define IEEE80211_EID_RSN       48u
#define IEEE80211_EID_EXT_RATES 50u
#define IEEE80211_EID_HT_OP     61u
#define IEEE80211_EID_VENDOR   221u

/*
 * Cipher and AKM suites (9.4.2.24.2, 9.4.2.24.3), written as the OUI
 * 00-0F-AC and the type in one number, which is the order they are on the
 * wire.
 */
#define IEEE80211_SUITE(type)        (0x000FAC00u | (uint32_t)(type))
#define IEEE80211_CIPHER_TKIP        IEEE80211_SUITE(2)
#define IEEE80211_CIPHER_CCMP        IEEE80211_SUITE(4)
#define IEEE80211_CIPHER_BIP_CMAC    IEEE80211_SUITE(6)
#define IEEE80211_CIPHER_GCMP        IEEE80211_SUITE(8)
#define IEEE80211_AKM_8021X          IEEE80211_SUITE(1)
#define IEEE80211_AKM_PSK            IEEE80211_SUITE(2)
#define IEEE80211_AKM_PSK_SHA256     IEEE80211_SUITE(6)
#define IEEE80211_AKM_SAE            IEEE80211_SUITE(8)

/* RSN Capabilities (9.4.2.24.4): management frame protection. */
#define IEEE80211_RSN_CAP_MFPR   0x0040u   /* required */
#define IEEE80211_RSN_CAP_MFPC   0x0080u   /* capable */

/* Status and reason codes a station uses or reports (9.4.1.7, 9.4.1.9). */
#define IEEE80211_STATUS_SUCCESS            0u
#define IEEE80211_REASON_UNSPECIFIED        1u
#define IEEE80211_REASON_PREV_AUTH_INVALID  2u
#define IEEE80211_REASON_LEAVING            3u
#define IEEE80211_REASON_INACTIVITY         4u
#define IEEE80211_REASON_4WAY_TIMEOUT      15u
#define IEEE80211_REASON_GROUP_TIMEOUT     16u
#define IEEE80211_REASON_IE_DIFFERENT      17u

/* Authentication algorithms (9.4.1.1). */
#define IEEE80211_AUTH_OPEN   0u
#define IEEE80211_AUTH_SAE    3u

#define IEEE80211_ADDR        6u
#define IEEE80211_SSID_MAX   32u
#define IEEE80211_RATES_MAX  16u    /* Supported Rates and Extended, together */
#define IEEE80211_SUITES_MAX  4u    /* pairwise ciphers and AKMs kept of each */
#define IEEE80211_ELEMENT_MAX 257u  /* an element whole: ID, length, 255 */
#define IEEE80211_MGMT_HDR   24u

/* LLC/SNAP's ethertype for EAPOL (IEEE 802.1X): the driver hands these
 * frames to `wifid`, and every other data frame to the network stack. */
#define IEEE80211_ETHERTYPE_EAPOL 0x888Eu

/*
 * **A MAC header, read** (9.2.3): the frame control split into type,
 * subtype and flags, the addresses, the sequence number and fragment.
 * `addr4` is there only in a frame both to and from the distribution
 * system, and the QoS Control field only in a QoS data frame; `length` is
 * where the body starts. A control frame has only `addr1`.
 */
struct ieee80211_hdr {
    uint8_t  type;
    uint8_t  subtype;
    uint8_t  flags;
    uint16_t duration;
    uint8_t  addr1[IEEE80211_ADDR];
    uint8_t  addr2[IEEE80211_ADDR];
    uint8_t  addr3[IEEE80211_ADDR];
    uint8_t  addr4[IEEE80211_ADDR];
    bool     has_addr4;
    bool     qos;
    uint16_t qos_control;
    uint16_t sequence;     /* 12 bits */
    uint8_t  fragment;     /* 4 bits */
    unsigned length;
};

int ieee80211_parse_header(const uint8_t *frame, unsigned length,
                           struct ieee80211_hdr *out);

/*
 * **The RSN element, read** (9.4.2.24). Everything after the version is
 * optional, and an element that stops after a whole field means the
 * defaults for what is left: CCMP for the ciphers, 802.1X for the AKM.
 * An element that stops halfway through a field is malformed. More than
 * `IEEE80211_SUITES_MAX` suites of a kind are counted and the first ones
 * kept; nobody advertises more.
 */
struct ieee80211_rsn {
    bool     present;
    uint16_t version;
    uint32_t group;
    unsigned pairwise_count;       /* kept, at most IEEE80211_SUITES_MAX */
    uint32_t pairwise[IEEE80211_SUITES_MAX];
    unsigned akm_count;
    uint32_t akm[IEEE80211_SUITES_MAX];
    uint16_t capabilities;
    unsigned pmkid_count;
    uint32_t group_mgmt;           /* 0 when the element did not name one */
};

/* `body` is the element's contents, after its ID and length. */
int ieee80211_parse_rsn(const uint8_t *body, unsigned length,
                        struct ieee80211_rsn *out);

bool ieee80211_rsn_has_pairwise(const struct ieee80211_rsn *r, uint32_t suite);
bool ieee80211_rsn_has_akm(const struct ieee80211_rsn *r, uint32_t suite);

/*
 * **A network, as a beacon or a probe response describes it** (9.3.3.2,
 * 9.3.3.10; the two bodies are laid out alike). `rsn_element` is the RSN
 * element's bytes exactly as the access point sent them, ID and length
 * included, because the four-way handshake's third message has to carry the
 * same bytes and is refused when it does not (12.7.6.4).
 *
 * `channel` is from the DS Parameter Set, or the HT Operation element's
 * primary channel on 5 GHz where there is no DS element; 0 when the frame
 * named neither. A hidden network sends an SSID of length 0, or of zeros.
 * The signal is the radio's, so the caller passes it in.
 */
struct ieee80211_bss {
    uint8_t  bssid[IEEE80211_ADDR];
    uint8_t  ssid[IEEE80211_SSID_MAX];
    uint8_t  ssid_length;
    bool     hidden;
    uint64_t timestamp;
    uint16_t beacon_interval;
    uint16_t capability;
    uint8_t  channel;
    uint8_t  dtim_count;                   /* from the TIM, beacons only */
    uint8_t  dtim_period;                  /* 0 when there was no TIM */
    uint8_t  rates[IEEE80211_RATES_MAX];   /* 500 kb/s units; 0x80 = basic */
    uint8_t  rate_count;
    bool     ht;                           /* 802.11n */
    bool     wmm;                          /* ...which wants this as well */
    uint8_t  ht_ampdu;                     /* its A-MPDU parameters */
    uint8_t  ht_mcs[2];                    /* rates with one stream, and with two */
    uint8_t  ht_protection;                /* 0 to 3, from HT Operation */
    bool     wpa1;                         /* the old vendor WPA element */
    struct ieee80211_rsn rsn;
    uint8_t  rsn_element[IEEE80211_ELEMENT_MAX];
    unsigned rsn_element_length;
    int      rssi;
};

int ieee80211_parse_beacon(const uint8_t *frame, unsigned length, int rssi,
                           struct ieee80211_bss *out);

/* Authentication (9.3.3.11): its algorithm, transaction number and status. */
struct ieee80211_auth {
    uint8_t  from[IEEE80211_ADDR];
    uint8_t  bssid[IEEE80211_ADDR];
    uint16_t algorithm;
    uint16_t transaction;
    uint16_t status;
};

int ieee80211_parse_auth(const uint8_t *frame, unsigned length,
                         struct ieee80211_auth *out);

/* An association or reassociation response (9.3.3.6): status and AID. */
struct ieee80211_assoc_resp {
    uint8_t  from[IEEE80211_ADDR];
    uint16_t capability;
    uint16_t status;
    uint16_t aid;          /* the two top bits cleared (9.4.1.8) */
};

int ieee80211_parse_assoc_resp(const uint8_t *frame, unsigned length,
                               struct ieee80211_assoc_resp *out);

/* A deauthentication or disassociation (9.3.3.12, 9.3.3.5): who and why. */
struct ieee80211_leave {
    uint8_t  from[IEEE80211_ADDR];
    uint8_t  to[IEEE80211_ADDR];
    bool     deauth;       /* false: a disassociation */
    uint16_t reason;
};

int ieee80211_parse_leave(const uint8_t *frame, unsigned length,
                          struct ieee80211_leave *out);

/*
 * **Frames a station sends.** Each writes into `out` and returns the bytes
 * written, or 0 when `room` is too small or an argument cannot be said in
 * the frame (an SSID longer than 32 bytes, more rates than two elements
 * carry). `sequence` is the station's own counter, 12 bits.
 *
 * Rates go in Supported Rates, the first eight, and the rest in Extended
 * Supported Rates (9.4.2.3, 9.4.2.13).
 */

/* A probe request to everyone (9.3.3.9): `ssid_length` 0 asks every
 * network to answer, an SSID asks that one - which is how a hidden network
 * is found. */
unsigned ieee80211_build_probe_req(uint8_t *out, unsigned room,
                                   const uint8_t sa[IEEE80211_ADDR],
                                   const uint8_t *ssid, unsigned ssid_length,
                                   const uint8_t *rates, unsigned rate_count,
                                   uint16_t sequence);

/* Open System authentication's first frame (12.3.3.2). */
unsigned ieee80211_build_auth_open(uint8_t *out, unsigned room,
                                   const uint8_t bssid[IEEE80211_ADDR],
                                   const uint8_t sa[IEEE80211_ADDR],
                                   uint16_t sequence);

/* An association request (9.3.3.5): capability, listen interval, SSID,
 * rates, and the station's RSN element as bytes - `rsn_length` 0 for an
 * open network. */
unsigned ieee80211_build_assoc_req(uint8_t *out, unsigned room,
                                   const uint8_t bssid[IEEE80211_ADDR],
                                   const uint8_t sa[IEEE80211_ADDR],
                                   uint16_t capability, uint16_t listen,
                                   const uint8_t *ssid, unsigned ssid_length,
                                   const uint8_t *rates, unsigned rate_count,
                                   const uint8_t *rsn, unsigned rsn_length,
                                   uint16_t sequence);

/* A deauthentication with its reason (9.3.3.12). */
unsigned ieee80211_build_deauth(uint8_t *out, unsigned room,
                                const uint8_t da[IEEE80211_ADDR],
                                const uint8_t sa[IEEE80211_ADDR],
                                const uint8_t bssid[IEEE80211_ADDR],
                                uint16_t reason, uint16_t sequence);

/*
 * A station's RSN element, whole: version 1, the group cipher the network
 * uses, one pairwise cipher, one AKM, and the capabilities - 22 bytes. For
 * WPA2-Personal that is CCMP and PSK.
 */
unsigned ieee80211_build_rsn(uint8_t *out, unsigned room, uint32_t group,
                             uint32_t pairwise, uint32_t akm,
                             uint16_t capabilities);

/*
 * **Data frames and Ethernet II** (9.3.2.1, RFC 1042). Out, an Ethernet
 * frame becomes a data frame to the distribution system: addresses BSSID,
 * source, destination, then AA AA 03 00 00 00, the ethertype and the
 * payload. In, a data frame from the distribution system - plain or QoS -
 * becomes destination, source, ethertype and payload; Bridge-Tunnel SNAP
 * (00 00 F8) is read as RFC 1042 is.
 *
 * Refused in: a frame still marked protected (the radio decrypts before
 * this), a frame with no data (the null subtypes), a four-address frame,
 * an A-MSDU, and LLC that is not SNAP - an 802.3 length has nowhere to go
 * in Ethernet II. Out, an ethertype under 0x0600 is a length and refused.
 */
unsigned ieee80211_from_ethernet(uint8_t *out, unsigned room,
                                 const uint8_t *eth, unsigned eth_length,
                                 const uint8_t bssid[IEEE80211_ADDR],
                                 uint16_t sequence);

int ieee80211_to_ethernet(uint8_t *out, unsigned room,
                          const uint8_t *frame, unsigned length,
                          unsigned *out_length);

/* What a radio can do of 802.11n, as its HT Capabilities element says it
 * (9.4.2.55). No streams is a radio without it. */
struct ieee80211_ht {
    uint16_t capabilities;
    uint8_t  ampdu;
    uint8_t  streams;
};

/* That element and WMM's, which end an association request for 802.11n. */
#define IEEE80211_HT_ELEMENTS 37u
unsigned ieee80211_put_ht(uint8_t *out, unsigned room, const struct ieee80211_ht *ht);

/* True for an association request that asks for 802.11n. */
bool ieee80211_asks_ht(const uint8_t *frame, unsigned length);

#endif /* KOSMOS_SERVERS_WIFI_IEEE80211_H */
