/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

/*
 * The process that drives a Realtek RTL8111/8168: the chip itself is
 * `r8169_chip.c`'s and the network stack's questions `ethserve.c`'s. This
 * finds the card, waits for its interrupts and passes frames between the two.
 */

#include <string.h>

#include "kosmos.h"
#include "mmio.h"
#include "init/say.h"
#include "ethserve.h"
#include "r8169_chip.h"

#define REGION_PAGES ((R8169_REGION_BYTES + 4095u) / 4096u)
#define ANSWER_TICKS 25ul       /* the longest between looks at the card */
#define POLL_TICKS   1ul        /* and without an interrupt */

static struct {
    struct r8169    chip;
    struct ethserve serve;
    uintptr_t       regs;
    long            irq;
    uint64_t        hz;
    unsigned long   tick_hz;
    uint64_t        started;
    bool            counted;
} card;

bool r8169_server(long console_cap, long frames_cap);

static uint32_t read_reg(void *ctx, unsigned at, unsigned bytes)
{
    (void)ctx;
    return bytes == 1u ? mmio_read8(card.regs + at)
         : bytes == 2u ? mmio_read16(card.regs + at) : mmio_read32(card.regs + at);
}

static void write_reg(void *ctx, unsigned at, unsigned bytes, uint32_t v)
{
    (void)ctx;

    if (bytes == 1u) {
        mmio_write8(card.regs + at, (uint8_t)v);
    } else if (bytes == 2u) {
        mmio_write16(card.regs + at, (uint16_t)v);
    } else {
        mmio_write32(card.regs + at, v);
    }
}

/* Sleeps for a wait of a tick or more; a shorter one is watched for. */
static void wait_us(void *ctx, unsigned us)
{
    uint64_t end = kosmos_ticks() + (uint64_t)us * card.hz / 1000000u + 1u;

    (void)ctx;

    if (us >= 1000000u / card.tick_hz) {
        kosmos_sleep((uint64_t)us * card.tick_hz / 1000000u + 1u);
    }

    while (kosmos_ticks() < end) {
    }
}

static void barrier(void)
{
    __sync_synchronize();
}

static const struct r8169_bus bus = { NULL, read_reg, write_reg, wait_us, barrier };

static bool send_frame(const uint8_t *frame, unsigned length)
{
    return r8169_send(&card.chip, frame, length);
}

static void arrived(void *ctx, const uint8_t *frame, unsigned length)
{
    (void)ctx;
    ethserve_arrived(&card.serve, frame, length);
}

static void begin(struct say_line *line, const char *text)
{
    say_begin(line);
    say_text(line, "r8169: ");
    say_text(line, text);
}

static void say_plain(struct say_line *line, const char *text)
{
    begin(line, text);
    say_send(card.serve.console, line);
}

static bool memory(struct r8169 *c)
{
    long region = kosmos_mem_create_flags(REGION_PAGES, MEM_CONTIGUOUS);
    long mapped = region < 0 ? region : kosmos_mem_map(region);
    long phys = mapped < 0 ? mapped : kosmos_mem_phys(region);

    if (region < 0 || mapped < 0 || phys <= 0) {
        return false;
    }

    c->mem = (uint8_t *)(uintptr_t)mapped;
    c->phys = (uint64_t)phys;
    return true;
}

static void say_card(struct say_line *line, const struct dev_info *dev)
{
    const char *name = "";
    unsigned i;

    (void)r8169_kind_of(card.chip.xid, &name);
    begin(line, name);
    say_text(line, ", XID ");
    say_hex(line, card.chip.xid, 3);
    say_text(line, ", at ");
    say_hex(line, (dev->where >> 8) & 0xFFu, 2);
    say_text(line, ":");
    say_hex(line, (dev->where >> 3) & 0x1Fu, 2);
    say_text(line, ", MAC ");

    for (i = 0; i < 6u; i++) {
        say_text(line, i != 0 ? ":" : "");
        say_hex(line, card.chip.mac[i], 2);
    }

    say_text(line, ", interrupt ");
    say_dec(line, dev->intid);
    say_text(line, card.irq < 0 ? " not claimed, so polled" : "");
    say_send(card.serve.console, line);
}

/* Starts the card. False leaves the machine without it, the reason said. */
static bool bring_up(struct say_line *line, const struct dev_info *dev)
{
    long regs = kosmos_dev_map(dev->base, (dev->size + 4095u) / 4096u);

    if (regs < 0) {
        say_plain(line, "the card's registers could not be mapped");
        return false;
    }

    card.regs = (uintptr_t)regs;
    card.chip.bus = &bus;

    if (!r8169_identify(&card.chip)) {
        begin(line, "a chip this does not drive, XID ");
        say_hex(line, card.chip.xid, 3);
        say_send(card.serve.console, line);
        return false;
    }

    if (!r8169_quiet(&card.chip)) {
        say_plain(line, "the card did not come out of its reset");
        return false;
    }

    (void)kosmos_dev_reach(DEV_REALTEK_ETHERNET, 0);

    if (!memory(&card.chip)) {
        say_plain(line, "no memory the card can reach for its rings");
        return false;
    }

    if (!r8169_start(&card.chip)) {
        say_plain(line, "the card did not start, or has no address of its own");
        return false;
    }

    card.irq = kosmos_irq_claim(dev->intid);
    card.started = kosmos_ticks();
    memcpy(card.serve.mac, card.chip.mac, 6);
    say_card(line, dev);
    return true;
}

/* What went through in the first ten seconds, said once. */
static void say_counts(struct say_line *line)
{
    if (card.counted || kosmos_ticks() - card.started < 10u * card.hz) {
        return;
    }

    card.counted = true;
    begin(line, "in ten seconds, ");
    say_dec(line, card.chip.received);
    say_text(line, " frames received, ");
    say_dec(line, card.serve.dropped);
    say_text(line, " of them dropped, ");
    say_dec(line, card.chip.errors);
    say_text(line, " damaged, ");
    say_dec(line, card.chip.sent);
    say_text(line, " sent, ");
    say_dec(line, card.chip.refused);
    say_text(line, " refused");
    say_send(card.serve.console, line);
}

/* Everything the card has, with its interrupts masked meanwhile: one that
 * comes while they are is raised when they are let through again. */
static void look(struct say_line *line)
{
    struct r8169_link link;
    unsigned long before = card.serve.received;

    (void)r8169_events(&card.chip);
    r8169_reclaim(&card.chip);

    (void)r8169_receive(&card.chip, arrived, NULL);

    if (card.serve.received != before) {
        (void)kosmos_net_wake();
    }

    r8169_link(&card.chip, &link);
    ethserve_link(&card.serve, line, link.up, link.mbps, link.full_duplex);
    say_counts(line);

    if (card.irq >= 0) {
        (void)kosmos_irq_ack(card.irq);
        r8169_listen(&card.chip);
    }
}

/* False when there is no such card, before anything is touched. A machine
 * with an Intel one as well uses that. */
bool r8169_server(long console_cap, long frames_cap)
{
    static const char name[] = "r8169";
    const long ends[1] = { frames_cap };
    struct dev_info dev, intel;
    struct sysinfo info;
    struct say_line line;

    if (kosmos_dev_find(DEV_INTEL_ETHERNET, 0, &intel) == 0
        || kosmos_dev_find(DEV_REALTEK_ETHERNET, 0, &dev) != 0) {
        return false;
    }

    (void)kosmos_setname(name, sizeof(name) - 1u);
    memset(&card, 0, sizeof(card));
    card.irq = -1;
    card.hz = 1000000u;
    card.tick_hz = 250u;

    if (kosmos_sysinfo(&info) == 0 && info.counter_hz != 0 && info.tick_hz != 0) {
        card.hz = info.counter_hz;
        card.tick_hz = info.tick_hz;
    }

    ethserve_init(&card.serve, name, console_cap, frames_cap);
    card.serve.send = send_frame;
    card.serve.present = bring_up(&line, &dev);

    for (;;) {
        long woke;

        if (card.serve.present && card.irq >= 0) {
            woke = kosmos_irq_wait_any(&card.irq, 1, ANSWER_TICKS, ends, 1u);
        } else {
            woke = kosmos_irq_wait_any(NULL, 0, card.serve.present ? POLL_TICKS : 0ul,
                                       ends, 1u);
        }

        if (woke < 0 && woke != SYS_NO_INTERRUPT) {
            kosmos_exit(0);
        }

        if (card.serve.present) {
            look(&line);
        }

        ethserve_answer(&card.serve, &line);
    }
}
