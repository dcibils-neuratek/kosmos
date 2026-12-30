/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_NET_R8169_CHIP_H
#define KOSMOS_DRIVERS_NET_R8169_CHIP_H

/*
 * Realtek's RTL8111/8168 gigabit Ethernet controllers: how one is started,
 * and how frames go through its two descriptor rings.
 *
 * No system calls in here. The registers and the clock are reached through
 * `struct r8169_bus`, so `tools/test_r8169.c` runs this against a simulated
 * chip. QEMU has no model of one.
 *
 * Every register, value and order is from Linux's `r8169_main.c` and
 * `r8169_phy_config.c` (torvalds/linux master, read on 28 December 2026).
 * The PHY firmware files Linux can load are not used; it runs without them
 * too.
 */

#include <stdbool.h>
#include <stdint.h>

#define R8169_VENDOR_REALTEK 0x10ECu

/* Descriptors each way. The receive ring holds about three milliseconds of
 * full-size frames at a gigabit, as `ethring.h` does. */
#define R8169_RX_SLOTS   256u
#define R8169_TX_SLOTS   64u
#define R8169_DESC_BYTES 16u
#define R8169_FRAME_SLOT 2048u

/* One region: a page for each ring, then the frames. */
#define R8169_RX_DESC_AT   0u
#define R8169_TX_DESC_AT   4096u
#define R8169_RX_FRAMES_AT 8192u
#define R8169_TX_FRAMES_AT (R8169_RX_FRAMES_AT + R8169_RX_SLOTS * R8169_FRAME_SLOT)
#define R8169_REGION_BYTES (R8169_TX_FRAMES_AT + R8169_TX_SLOTS * R8169_FRAME_SLOT)

/* The generations this starts, by Linux's `RTL_GIGA_MAC_VER_` numbers. */
enum r8169_kind {
    R8169_UNKNOWN = 0,
    R8169_E_VL = 34,
    R8169_F_1  = 35,
    R8169_F_2  = 36,
    R8169_G    = 40,
    R8169_GU   = 42,
    R8169_H    = 46,
    R8169_EP   = 51,
};

struct r8169_bus {
    void     *ctx;
    uint32_t (*read)(void *ctx, unsigned at, unsigned bytes);
    void     (*write)(void *ctx, unsigned at, unsigned bytes, uint32_t value);
    void     (*wait_us)(void *ctx, unsigned us);
    void     (*barrier)(void);
};

struct r8169_link {
    bool     up;
    bool     full_duplex;
    unsigned mbps;
};

struct r8169 {
    const struct r8169_bus *bus;
    enum r8169_kind kind;
    unsigned    xid;            /* which chip it says it is */
    uint8_t    *mem;            /* the region, mapped here */
    uint64_t    phys;           /* and where the card finds it */
    uint8_t     mac[6];
    unsigned    phy_page;       /* the PHY's page on the G and later */
    unsigned    rx_next;
    unsigned    tx_next, tx_clean, tx_used;
    unsigned long sent, received, errors, refused;
};

/* The chip an identifier names, or R8169_UNKNOWN. `name` may be NULL. */
enum r8169_kind r8169_kind_of(unsigned xid, const char **name);

/* Reads which chip is there. False for one this does not start. */
bool r8169_identify(struct r8169 *c);

/* Resets and starts the chip on `mem`. False when it does not come out of
 * its reset or has no address of its own. Interrupts are left masked. */
bool r8169_quiet(struct r8169 *c);

/* Started, after `r8169_quiet` and with its memory given. */
bool r8169_start(struct r8169 *c);

/* What happened since the last call, with interrupts masked until
 * `r8169_listen` is called. */
unsigned r8169_events(struct r8169 *c);
void r8169_listen(struct r8169 *c);

/* Queues a frame. False when it is not a frame or the ring is full. */
bool r8169_send(struct r8169 *c, const uint8_t *frame, unsigned length);

/* Takes back the descriptors of frames the chip has sent. */
void r8169_reclaim(struct r8169 *c);

/* Hands every frame that arrived to `take`, and its buffer back to the
 * chip. Returns how many. */
unsigned r8169_receive(struct r8169 *c,
                       void (*take)(void *ctx, const uint8_t *frame, unsigned length),
                       void *ctx);

void r8169_link(struct r8169 *c, struct r8169_link *out);

#endif /* KOSMOS_DRIVERS_NET_R8169_CHIP_H */
