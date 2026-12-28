/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

/*
 * The Realtek RTL8111/8168 driver's chip code (`r8169_chip.c`) against a
 * simulated chip: each generation it starts, frames both ways, both rings
 * around their ends, and a chip that sends nothing.
 *
 * The simulated chip holds the driver to the chip's own rules, and `broke`
 * counts each one broken: a configuration register written while locked, a
 * ring address written while the chip runs, a descriptor pointing outside
 * the region. It cannot show that the values written suit real hardware.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "r8169_chip.h"

#define FLAG 0x80000000u
#define PHYS 0x123400000ull     /* above 4 GB, so both halves count */

static int checks, failures;

static void check(bool ok, const char *what, enum r8169_kind kind)
{
    checks++;

    if (!ok) {
        failures++;
        printf("  %s (kind %d)\n", what, (int)kind);
    }
}

static struct {
    enum r8169_kind kind;
    uint8_t   reg[256];
    uint32_t  xid;
    uint32_t  eri[0x1000 / 4];
    uint16_t  ocp[0x10000 / 2], ephy[32], phy[0x10000 / 2], old_phy[32];
    uint8_t  *mem;
    unsigned  rx_at, tx_at;
    bool      never_resets, never_sends;
    int       broke, resets, polls;
    unsigned long us;
    uint8_t   out[4096][R8169_FRAME_SLOT];
    unsigned  out_length[4096], outs;
    bool      negotiated;
} sim;

static uint32_t at32(unsigned at)
{
    uint32_t v;

    memcpy(&v, sim.reg + at, 4);
    return v;
}

static void set32(unsigned at, uint32_t v)
{
    memcpy(sim.reg + at, &v, 4);
}

static uint32_t *word(unsigned at)
{
    return (uint32_t *)(void *)(sim.mem + at);
}

static uint64_t ring(unsigned low, unsigned high)
{
    return ((uint64_t)at32(high) << 32) | at32(low);
}

static bool inside(uint64_t at, unsigned bytes)
{
    return at >= PHYS && at + bytes <= PHYS + R8169_REGION_BYTES;
}

static void phy_wrote(unsigned address, uint16_t v)
{
    if (address == 0xA400u) {
        sim.negotiated = (v & 0x1200u) == 0x1200u;
        v &= 0x7FFFu;                   /* its reset is over at once */
        sim.reg[0x6C] = sim.negotiated ? 0x13 : 0;
    }

    sim.phy[address / 2u] = v;
}

static void transmit(void)
{
    uint64_t base = ring(0x20, 0x24);
    unsigned looked;

    if ((sim.reg[0x37] & 0x04u) == 0 || sim.never_sends) {
        return;
    }

    for (looked = 0; looked < R8169_TX_SLOTS; looked++) {
        uint32_t *d = word((unsigned)(base - PHYS) + sim.tx_at * 16u);
        uint64_t at = ((uint64_t)d[3] << 32) | d[2];
        unsigned length = d[0] & 0xFFFFu;

        if ((d[0] & FLAG) == 0) {
            break;
        }

        if ((d[0] & 0x30000000u) != 0x30000000u || !inside(at, length)
            || (at & 7u) != 0) {
            sim.broke++;
            break;
        }

        memcpy(sim.out[sim.outs % 4096u], sim.mem + (at - PHYS), length);
        sim.out_length[sim.outs++ % 4096u] = length;
        d[0] &= ~FLAG;
        sim.tx_at = (d[0] & 0x40000000u) != 0 ? 0 : sim.tx_at + 1u;
        sim.reg[0x3E] |= 0x04u;
    }
}

/* A frame off the wire. False when the chip lets it go. */
static bool arrives(const uint8_t *frame, unsigned length, uint32_t bits)
{
    uint64_t base = ring(0xE4, 0xE8), at;
    uint32_t *d, accept = at32(0x44);
    bool wanted = (frame[0] & 1u) != 0 ? (accept & 0x0Cu) == 0x0Cu
                : (accept & 0x02u) != 0 && memcmp(frame, sim.reg, 6) == 0;

    if ((sim.reg[0x37] & 0x08u) == 0 || !wanted) {
        return false;
    }

    if (sim.kind >= R8169_G && (at32(0xF0) & (1u << 19)) != 0) {
        return false;                   /* its receive path is shut */
    }

    d = word((unsigned)(base - PHYS) + sim.rx_at * 16u);

    if ((d[0] & FLAG) == 0) {
        sim.reg[0x3E] |= 0x10u;
        return false;
    }

    at = ((uint64_t)d[3] << 32) | d[2];

    if (!inside(at, d[0] & 0x3FFFu) || (d[0] & 0x3FFFu) < length + 4u) {
        sim.broke++;
        return false;
    }

    memcpy(sim.mem + (at - PHYS), frame, length);
    memset(sim.mem + (at - PHYS) + length, 0xCC, 4);
    d[0] = (d[0] & 0x40000000u) | 0x30000000u | bits | (length + 4u);
    sim.rx_at = (d[0] & 0x40000000u) != 0 ? 0 : sim.rx_at + 1u;
    sim.reg[0x3E] |= 0x01u;
    return true;
}

static uint32_t sim_read(void *ctx, unsigned at, unsigned bytes)
{
    uint32_t v = 0;

    (void)ctx;

    if (at == 0x40u) {
        return (at32(0x40) & 0x030FF7FFu) | (sim.xid << 20) | (1u << 11);
    }

    memcpy(&v, sim.reg + at, bytes);
    return v;
}

static void sim_write(void *ctx, unsigned at, unsigned bytes, uint32_t v)
{
    unsigned reg = (v >> 16) & 0x1Fu;

    (void)ctx;

    if (((at >= 0x51u && at <= 0x56u) || at < 8u) && sim.reg[0x50] != 0xC0u) {
        sim.broke++;
        return;
    }

    if ((at == 0x20u || at == 0x24u || at == 0xE4u || at == 0xE8u)
        && (sim.reg[0x37] & 0x0Cu) != 0) {
        sim.broke++;
    }

    switch (at) {
    case 0x37:
        if ((v & 0x10u) != 0) {
            sim.resets++;
            sim.rx_at = sim.tx_at = 0;
            sim.reg[0x37] = sim.never_resets ? 0x10 : 0;
            return;
        }

        /* Turned on with no rings to run on. */
        if (sim.resets > 0 && (v & 0x0Cu) != 0 && (ring(0x20, 0x24) < PHYS || ring(0xE4, 0xE8) < PHYS)) {
            sim.broke++;
        }

        break;
    case 0x38:
        sim.polls++;
        transmit();
        return;
    case 0x3E:
        sim.reg[0x3E] &= (uint8_t)~v;
        sim.reg[0x3F] &= (uint8_t)~(v >> 8);
        return;
    case 0x60:
        if (sim.kind >= R8169_G) {
            sim.broke++;                /* these have no such register */
        } else if ((v & FLAG) != 0) {
            if (reg == 0x1Fu || sim.old_phy[0x1F] != 0) {
                sim.old_phy[reg] = (uint16_t)v;
            } else {
                phy_wrote(0xA400u + reg * 2u, (uint16_t)v);
            }

            set32(0x60, v & ~FLAG);
        } else {
            set32(0x60, FLAG | (reg != 0x1Fu && sim.old_phy[0x1F] == 0
                                ? sim.phy[(0xA400u + reg * 2u) / 2u]
                                : sim.old_phy[reg]));
        }

        return;
    case 0x74: {
        uint32_t *e = &sim.eri[(v & 0xFFFu) / 4u], lanes = 0;
        unsigned i;

        for (i = 0; i < 4u; i++) {
            lanes |= (v >> (12u + i) & 1u) != 0 ? 0xFFu << (i * 8u) : 0;
        }

        if ((v & FLAG) != 0) {
            *e = (*e & ~lanes) | (at32(0x70) & lanes);
            set32(0x74, v & ~FLAG);
        } else {
            set32(0x70, *e);
            set32(0x74, v | FLAG);
        }

        return;
    }
    case 0x80:
        if ((v & FLAG) != 0) {
            sim.ephy[reg] = (uint16_t)v;
            set32(0x80, v & ~FLAG);
        } else {
            set32(0x80, FLAG | sim.ephy[reg]);
        }

        return;
    case 0xB0:
        if ((v & FLAG) != 0) {
            sim.ocp[(v >> 15 & 0xFFFFu) / 2u] = (uint16_t)v;
        } else {
            set32(0xB0, sim.ocp[(v >> 15 & 0xFFFFu) / 2u]);
        }

        return;
    case 0xB8:
        if (sim.kind < R8169_G) {
            sim.broke++;
        } else if ((v & FLAG) != 0) {
            phy_wrote(v >> 15 & 0xFFFFu, (uint16_t)v);
            set32(0xB8, v & ~FLAG);
        } else {
            set32(0xB8, FLAG | sim.phy[(v >> 15 & 0xFFFFu) / 2u]);
        }

        return;
    default:
        break;
    }

    memcpy(sim.reg + at, &v, bytes);
}

static void sim_wait(void *ctx, unsigned us)
{
    (void)ctx;
    sim.us += us;
}

static void sim_barrier(void)
{
}

static const struct r8169_bus bus = { NULL, sim_read, sim_write, sim_wait, sim_barrier };
static const uint8_t address[6] = { 0x00, 0xE0, 0x4C, 0x68, 0x01, 0x02 };

/* The chip as firmware leaves it: running, on rings of its own. */
static void power_on(struct r8169 *c, enum r8169_kind kind, unsigned xid)
{
    uint8_t *mem = sim.mem;

    memset(&sim, 0, sizeof(sim));
    sim.mem = mem;
    memset(mem, 0xEE, R8169_REGION_BYTES);
    sim.kind = kind;
    sim.xid = xid;
    memcpy(&sim.eri[0xE0 / 4], address, 4);
    memcpy(&sim.eri[0xE4 / 4], address + 4, 2);

    if (kind == R8169_E_VL) {
        memcpy(sim.reg, address, 6);
        memset(&sim.eri[0xE0 / 4], 0, 8);
    }

    sim.reg[0x37] = 0x0C;
    sim.reg[0xD3] = 0x80 | 0x32;
    sim.reg[0xFB] = 0x20;
    sim.reg[0x56] = 0x01;
    sim.reg[0x53] = 0x80;
    set32(0xF0, 1u << 19);

    memset(c, 0, sizeof(*c));
    c->bus = &bus;
    c->mem = mem;
    c->phys = PHYS;
}

struct got {
    unsigned frames, wrong;
    unsigned next;
};

static void fill(uint8_t *f, const uint8_t *to, unsigned length, unsigned n)
{
    unsigned i;

    memcpy(f, to, 6);

    for (i = 6; i < length; i++) {
        f[i] = (uint8_t)(n * 7u + i);
    }
}

static void take(void *ctx, const uint8_t *frame, unsigned length)
{
    struct got *g = ctx;
    uint8_t want[R8169_FRAME_SLOT];
    unsigned size = 60u + g->next * 13u % 1455u;

    fill(want, address, size, g->next++);
    g->frames++;

    if (length != size || memcmp(frame, want, size) != 0) {
        g->wrong++;
    }
}

static void count(void *ctx, const uint8_t *frame, unsigned length)
{
    (void)frame;
    (void)length;
    (*(unsigned *)ctx)++;
}

static void one_chip(enum r8169_kind kind, unsigned xid)
{
    static const uint8_t everyone[6] = { 255, 255, 255, 255, 255, 255 };
    static const uint8_t group[6] = { 0x01, 0x00, 0x5E, 0x00, 0x00, 0xFB };
    static const uint8_t other[6] = { 0x02, 1, 2, 3, 4, 5 };
    uint8_t f[R8169_FRAME_SLOT];
    struct r8169 c;
    struct r8169_link link;
    struct got g = { 0, 0, 0 };
    unsigned i, seen = 0;

    power_on(&c, kind, xid);
    check(r8169_identify(&c) && c.kind == kind, "not known by its identifier", kind);
    check(r8169_start(&c), "did not start", kind);
    check(memcmp(c.mac, address, 6) == 0 && memcmp(sim.reg, address, 6) == 0,
          "its address was read or written wrongly", kind);
    check(sim.resets == 1 && sim.reg[0x37] == 0x0C, "not reset once and running", kind);
    check(sim.reg[0x50] == 0, "its configuration left unlocked", kind);
    check((sim.reg[0x56] & 1u) == 0 && (sim.reg[0x53] & 0x80u) == 0,
          "the link's power saving left on", kind);
    check((sim.reg[0xD3] & 0x80u) == 0, "left in the firmware's hands", kind);
    check(sim.negotiated && sim.phy[0xA408 / 2] == 0x0DE1
          && sim.phy[0xA412 / 2] == 0x0200, "a gigabit not offered to the far end", kind);
    check(at32(0x3C) << 16 == 0, "interrupts on before anyone listens", kind);
    check(sim.us < 2000000u, "took more than two seconds", kind);

    r8169_link(&c, &link);
    check(link.up && link.mbps == 1000u && link.full_duplex, "its link read wrongly", kind);

    /* Received: three times round the ring, in batches. */
    r8169_listen(&c);
    check((sim.reg[0x3C] & 0x21u) == 0x21u, "not listening", kind);

    for (i = 0; i < 3u * R8169_RX_SLOTS + 5u; i++) {
        unsigned size = 60u + i * 13u % 1455u;

        fill(f, address, size, i);

        if (!arrives(f, size, 0)) {
            check(false, "a frame for this machine was let go", kind);
            break;
        }

        if (i % 100u == 99u) {
            check((r8169_events(&c) & 1u) != 0, "an arrival not said", kind);
            (void)r8169_receive(&c, take, &g);
            r8169_listen(&c);
        }
    }

    (void)r8169_receive(&c, take, &g);
    check(g.frames == 3u * R8169_RX_SLOTS + 5u && g.wrong == 0,
          "frames received lost or changed", kind);

    /* A full ring: 256 kept, the next let go, and it goes on after. */
    fill(f, address, 60, 0);

    for (i = 0; i < R8169_RX_SLOTS; i++) {
        (void)arrives(f, 60, 0);
    }

    check(!arrives(f, 60, 0), "a frame written over one not yet read", kind);
    check(r8169_receive(&c, count, &seen) == R8169_RX_SLOTS && arrives(f, 60, 0)
          && r8169_receive(&c, count, &seen) == 1u, "stopped after a full ring", kind);

    /* Broadcast and multicast in, another machine's out, damaged not handed on. */
    seen = 0;
    fill(f, everyone, 60, 0);
    check(arrives(f, 60, 0), "broadcast not let in", kind);
    fill(f, group, 60, 0);
    check(arrives(f, 60, 0), "multicast not let in", kind);
    fill(f, other, 60, 0);
    check(!arrives(f, 60, 0), "another machine's frame let in", kind);
    fill(f, address, 60, 0);
    (void)arrives(f, 60, 1u << 21);
    (void)r8169_receive(&c, count, &seen);
    check(seen == 2u && c.errors == 1u, "a damaged frame handed on", kind);

    /* Sent: twice round the ring and more, whole. */
    sim.outs = 0;

    for (i = 0; i < 150u; i++) {
        fill(f, other, 60u + i * 9u, i);

        if (!r8169_send(&c, f, 60u + i * 9u) || sim.outs != i + 1u
            || sim.out_length[i] != 60u + i * 9u
            || memcmp(sim.out[i], f, 60u + i * 9u) != 0) {
            check(false, "a frame sent lost or changed", kind);
            break;
        }
    }

    r8169_reclaim(&c);
    check(c.sent == 150u && c.tx_used == 0, "frames sent not counted", kind);
    fill(f, other, 42, 1);
    check(r8169_send(&c, f, 42) && sim.out_length[150] == 60u
          && sim.out[150][42] == 0 && sim.out[150][59] == 0,
          "a short frame not padded with nought", kind);
    check(!r8169_send(&c, f, 13) && !r8169_send(&c, f, 1600), "a wrong length sent", kind);

    /* A chip that sends nothing: the ring fills, and nobody waits. */
    r8169_reclaim(&c);
    sim.never_sends = true;
    sim.us = 0;

    for (i = 0; i < R8169_TX_SLOTS; i++) {
        (void)r8169_send(&c, f, 60);
    }

    check(!r8169_send(&c, f, 60) && c.refused == 1u && sim.us == 0,
          "a chip that sends nothing held the driver", kind);
    sim.never_sends = false;
    transmit();
    check(r8169_send(&c, f, 60), "did not send again after", kind);

    /* The cable out. */
    sim.reg[0x6C] = 0;
    sim.reg[0x3E] |= 0x20u;
    check((r8169_events(&c) & 0x20u) != 0, "the cable's change not said", kind);
    r8169_link(&c, &link);
    check(!link.up && link.mbps == 0, "a link with no cable", kind);

    check(sim.broke == 0, "one of the chip's rules broken", kind);

    if (sim.broke != 0) {
        printf("    %d times\n", sim.broke);
    }
}

int main(void)
{
    static const struct {
        enum r8169_kind kind;
        unsigned xid;
    } all[] = {
        { R8169_E_VL, 0x2C9 }, { R8169_F_1, 0x480 }, { R8169_F_2, 0x481 },
        { R8169_G, 0x4C0 }, { R8169_GU, 0x509 }, { R8169_H, 0x541 },
        { R8169_EP, 0x502 },
    };
    struct r8169 c;
    const char *name = NULL;
    unsigned i;

    sim.mem = aligned_alloc(4096, (R8169_REGION_BYTES + 4095u) & ~4095u);

    for (i = 0; i < sizeof(all) / sizeof(all[0]); i++) {
        one_chip(all[i].kind, all[i].xid);
    }

    /* A chip not known is touched by nothing but the question. */
    power_on(&c, R8169_UNKNOWN, 0x609);
    check(!r8169_identify(&c) && sim.resets == 0, "an unknown chip taken", R8169_UNKNOWN);
    check(r8169_kind_of(0x541, &name) == R8169_H && strcmp(name, "RTL8168h") == 0,
          "a chip's name", R8169_H);

    power_on(&c, R8169_H, 0x541);
    sim.never_resets = true;
    check(r8169_identify(&c) && !r8169_start(&c), "started without its reset", R8169_H);

    power_on(&c, R8169_H, 0x541);
    memset(&sim.eri[0xE0 / 4], 0, 8);
    check(r8169_identify(&c) && !r8169_start(&c), "started with no address", R8169_H);

    printf("%s: %d of %d checks on the RTL8168's start and rings, seven chips\n",
           failures == 0 ? "PASS" : "FAIL", checks - failures, checks);
    return failures == 0 ? 0 : 1;
}
