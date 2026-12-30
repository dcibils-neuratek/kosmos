/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_WIFIRING_H
#define KOSMOS_WIFIRING_H

#include <stdint.h>

#include "tcpring.h"            /* RING_BARRIER, and the argument for it */

/*
 * **The station and its radio** (`docs/wifi.md` W7 and W8e): what passes
 * between `wifid`, which decides, and the driver that holds a real radio -
 * `xhci.c` for a Realtek dongle today, `iwx.c` when W8 gets there.
 *
 * **A region, made by `wifid` and handed over once**, with `WIFI_RADIO_OP_
 * ATTACH` on the driver's door. Two rings, single-producer and
 * single-consumer each, the discipline `ethring.h` and `hciring.h` follow:
 *
 *   `down` - `wifid` fills, the driver takes: what the station asked for.
 *   `up`   - the driver fills, `wifid` takes: what the radio heard that is
 *            the station's - management frames, and EAPOL.
 *
 * **Data frames are not here.** Once joined they go between the driver
 * and the network stack on the stack's own `ethring.h` ring, turned from
 * 802.11 into Ethernet and back inside the driver, so no data frame
 * crosses a third process (`docs/wifi.md`, *Data: a region or a message*).
 *
 * **Why the station's requests are in the ring, kinds beside frames.**
 * `docs/wifi.md` had "tune to 6" and "install this key" as messages and
 * only frames in the ring. Their *order* against the frames is what is
 * load-bearing, and two channels lose it: the station sends message 4 of
 * the handshake and then installs the pairwise key, and a key that reaches
 * the driver before message 4 has been given its descriptor sends message
 * 4 encrypted, which the access point cannot read; a probe request queued
 * before a tune goes out on the wrong channel. One ring is one order, with
 * nothing to reconcile and a bound that is the ring's size. Each request is
 * a fixed struct below - a declared shape, as a message's would be - and
 * what crosses as a message is only the doorbell: a pulse, `WIFI_PULSE_
 * KICK`, which never waits. A key in the region is between `wifid` and
 * the driver alone; the driver wipes its slot once taken.
 *
 * **What the radio is** - present, its address, its channel, how many
 * requests it has finished - is words in the region the driver writes and
 * `wifid` reads when it looks, as `ethring.h`'s `link` is; a pulse,
 * `WIFI_PULSE_RADIO`, says to look. So `wifid` makes one call to the
 * driver in its life, the attach, and never waits on it again
 * (CLAUDE.md, *Nothing on the desktop waits on a server*).
 *
 * The indices are monotonic and unsigned: `write - read` is right across
 * the wrap.
 */

#define WIFI_RING_MAGIC   0x4b494657u       /* 'WFIK' */

/* A slot holds one 802.11 frame without its FCS: a management frame is
 * at most a few hundred bytes from the station, a beacon from a busy
 * access point under 2 KB; one that would not fit is dropped and counted. */
#define WIFI_RING_SLOT    2048u

/* Thirty-two each way: a scan's beacons arrive a few a channel, a join is
 * a handful of frames, and `wifid` looks every 20 ms while either runs. */
#define WIFI_RING_SLOTS   32u

#define WIFI_RING_DATA    4096u

/* What a `down` slot holds. */
#define WIFI_DOWN_FRAME   1u    /* an 802.11 frame to send, as it is */
#define WIFI_DOWN_TUNE    2u    /* struct wifi_tune */
#define WIFI_DOWN_KEY     3u    /* struct wifi_key */
#define WIFI_DOWN_JOIN    4u    /* struct wifi_join: associated, link up */
#define WIFI_DOWN_LEAVE   5u    /* left: link down, every key gone */

/* What an `up` slot holds. */
#define WIFI_UP_FRAME     1u    /* an 802.11 frame heard, decrypted if it
                                 * was, its CCMP header and MIC taken off */

/* `radio`, the driver's to write. */
#define WIFI_RADIO_NONE   0u
#define WIFI_RADIO_READY  1u

/* The bands a radio can tune to, in `bands`. */
#define WIFI_BAND_24      1u
#define WIFI_BAND_5       2u

/* A slot's length and what it is, published with its index. */
struct wifi_slot {
    uint32_t length;
    uint8_t  kind;              /* WIFI_DOWN_* or WIFI_UP_* */
    uint8_t  channel;           /* up: the channel it was heard on */
    int8_t   rssi;              /* up: dBm, 0 when the radio did not say */
    uint8_t  reserved;
};

struct wifi_ring {
    uint32_t magic;
    uint32_t slots;             /* WIFI_RING_SLOTS, as `wifid` built it */
    uint32_t slot_bytes;        /* WIFI_RING_SLOT */
    volatile uint32_t driver;   /* the process of the driver that took the
                                 * ring, or 0: `wifid` looks whether it is
                                 * still there */

    /* Written by `wifid`, read by the driver. */
    volatile uint32_t down_write;
    volatile uint32_t down_read;    /* the driver advances this */

    /* Written by the driver, read by `wifid`. */
    volatile uint32_t up_write;
    volatile uint32_t up_read;      /* `wifid` advances this */
    volatile uint32_t up_dropped;   /* frames it had no slot for */

    /* The radio, the driver's words: `address` and `generation` are
     * written before `radio` is published as READY. */
    volatile uint32_t radio;        /* WIFI_RADIO_* */
    volatile uint32_t generation;   /* a new one for each radio that arrives */
    volatile uint32_t channel;      /* tuned to, 0 before */
    volatile uint8_t  address[6];   /* the radio's own, from its efuse */
    volatile uint16_t vendor;       /* USB's, for the log */
    volatile uint16_t product;
    volatile uint16_t bands;        /* WIFI_BAND_*: what the radio can tune to */

    /* What it can do of 802.11n, as its HT Capabilities say it; no streams
     * is a radio without it. */
    volatile uint16_t ht_capabilities;
    volatile uint8_t  ht_ampdu;
    volatile uint8_t  ht_streams;

    /* The requests the driver has finished, and those that failed - a key
     * the chip would not take, a join or a tune that stopped. */
    volatile uint32_t done;
    volatile uint32_t failed;
    volatile uint32_t failed_kind;  /* the last that failed: WIFI_DOWN_* */
    volatile int32_t  failed_result;

    /* How fast the last data frame from the network came, in units of
     * 100 kb/s; 0 before the first one after a join. */
    volatile uint32_t rate;

    struct wifi_slot down_slot[WIFI_RING_SLOTS];
    struct wifi_slot up_slot[WIFI_RING_SLOTS];
};

#define WIFI_RING_REGION  (WIFI_RING_DATA + 2u * WIFI_RING_SLOTS * WIFI_RING_SLOT)
#define WIFI_RING_PAGES   ((WIFI_RING_REGION + 4095u) / 4096u)

_Static_assert(sizeof(struct wifi_ring) <= WIFI_RING_DATA,
               "the indices fit before the frames");
_Static_assert((WIFI_RING_SLOTS & (WIFI_RING_SLOTS - 1u)) == 0,
               "a wifi_ring's slots are a power of two");

/* The requests, each at the start of its slot. */
struct wifi_tune {
    uint32_t channel;           /* 1 to 14, or 36 and up on 5 GHz */
};

struct wifi_key {
    uint8_t  pairwise;          /* 1: the pairwise key; 0: a group key */
    uint8_t  index;             /* the key id, 0 to 3 */
    uint8_t  cipher;            /* the 00-0F-AC suite's type: 4 CCMP */
    uint8_t  length;            /* bytes of `key`: 16 for CCMP */
    uint8_t  addr[6];           /* pairwise: the access point; group: the BSSID */
    uint8_t  reserved[2];
    uint8_t  key[32];
    uint8_t  rsc[8];            /* group: the receive counter to start from,
                                 * little-endian as the handshake carries it */
};

struct wifi_join {
    uint8_t  bssid[6];
    uint16_t aid;               /* the association's id */
};

_Static_assert(sizeof(struct wifi_tune) == 4, "wifi_tune is 4 bytes");
_Static_assert(sizeof(struct wifi_key) == 52, "wifi_key is 52 bytes");
_Static_assert(sizeof(struct wifi_join) == 8, "wifi_join is 8 bytes");

static inline uint32_t wifi_ring_space(uint32_t write, uint32_t read)
{
    return WIFI_RING_SLOTS - (write - read);
}

static inline uint8_t *wifi_ring_down(struct wifi_ring *r, uint32_t index)
{
    return (uint8_t *)r + WIFI_RING_DATA
           + (index % WIFI_RING_SLOTS) * WIFI_RING_SLOT;
}

static inline uint8_t *wifi_ring_up(struct wifi_ring *r, uint32_t index)
{
    return (uint8_t *)r + WIFI_RING_DATA
           + (WIFI_RING_SLOTS + index % WIFI_RING_SLOTS) * WIFI_RING_SLOT;
}

/* The bytes and the slot's words visible before the index that publishes
 * them; `tcpring.h` has the argument for both orderings. */
static inline void wifi_ring_publish(volatile uint32_t *index, uint32_t to)
{
    RING_BARRIER();
    *index = to;
}

static inline uint32_t wifi_ring_acquire(const volatile uint32_t *index)
{
    uint32_t v = *index;

    RING_BARRIER();

    return v;
}

/* Whether a region handed over is one of these at all: the driver maps
 * what a caller sends it, and refuses a region of another shape rather
 * than reading lengths out of somebody else's bytes. */
static inline int wifi_ring_valid(const struct wifi_ring *r)
{
    return r != 0 && r->magic == WIFI_RING_MAGIC
           && r->slots == WIFI_RING_SLOTS && r->slot_bytes == WIFI_RING_SLOT;
}

/*
 * **The driver's door**: one operation, the attach, with the region's
 * capability travelling beside it. One station: a second attach is
 * refused while the first station's process lives, and taken when it has
 * ended, as the Bluetooth transport takes a host stack started again.
 */
#define WIFI_RADIO_OP_ATTACH  1u

#define WIFI_RADIO_OK          0u
#define WIFI_RADIO_ERR_NO_RING 2u
#define WIFI_RADIO_ERR_BAD_OP  3u
#define WIFI_RADIO_ERR_TAKEN   4u

struct wifi_radio_request {
    uint32_t op;
    uint32_t reserved;
};

struct wifi_radio_reply {
    uint32_t error;
    uint32_t radio;             /* WIFI_RADIO_*, as the ring says it */
    uint32_t generation;
};

_Static_assert(sizeof(struct wifi_radio_request) == 8, "8 bytes");
_Static_assert(sizeof(struct wifi_radio_reply) == 12, "12 bytes");

/*
 * **Pulses**, news that never waits (`docs/pulses.md`). The station pulses
 * the driver's door; the driver pulses the station's, `/Devices/wifi`,
 * with the radio's generation as the value.
 */
#define WIFI_PULSE_KICK   1u    /* to the driver: there is something in `down` */
#define WIFI_PULSE_RADIO  2u    /* to the station: the radio came or went */
#define WIFI_PULSE_MORE   3u    /* to the station: frames in `up`, or a
                                 * request finished */
#define WIFI_PULSE_DRIVER 4u    /* to the station: a driver that holds no
                                 * ring, started again or left by a station
                                 * that ended, asks for one */

#endif /* KOSMOS_WIFIRING_H */
