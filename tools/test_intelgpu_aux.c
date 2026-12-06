/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * `intelgpu_aux.c` held on the Mac (`docs/displaymodes.md` D3): QEMU has no
 * Intel GPU, so the M700 is the one machine whose AUX channel and GMBUS can
 * be asked. What can be held here is held two ways:
 *
 * - **the arithmetic**: every register offset, control word, header and
 *   GMBUS command against values worked by hand from the i915 and DRM
 *   macros `intelgpu_aux.h` cites;
 * - **the sequences**: a whole EDID read against a simulated monitor - a
 *   DisplayPort sink answering AUX as the DP 1.2 standard and DRM's helper
 *   expect, with its I2C bus and E-DDC segment pointer behind it, and an
 *   HDMI monitor behind GMBUS answering as i915's driver expects the
 *   controller to. Then the monitor made difficult: DEFERs, short
 *   replies, a sink that times out, a channel stuck busy, a monitor that
 *   is not there - each must end cleanly, inside the budget.
 *
 * Its control: `IGPUAUXTEST_BROKEN=1` makes the simulated sink keep its
 * segment pointer across a STOP and flips one byte of each expected
 * value, and the run must fail.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../user/drivers/display/intelgpu_aux.h"

static int checks, failed, broken;

static void check(int ok, const char *what)
{
    checks++;

    if (!ok) {
        failed++;
        printf("FAIL: %s\n", what);
    }
}

static uint32_t want32(uint32_t v)
{
    return broken ? v ^ 0x00010000u : v;
}

/*---- the monitor's bytes ----*/

static uint8_t EDID[512];

/* Four blocks, each its own pattern, the base block's extension count 3. */
static void make_edid(void)
{
    static const uint8_t header[8] = { 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00 };
    unsigned b, i;

    for (b = 0; b < 4; b++) {
        uint8_t sum = 0;

        for (i = 0; i < 127; i++) {
            EDID[b * 128 + i] = (uint8_t)(b * 61 + i * 7 + 1);
        }
        if (b == 0) {
            memcpy(EDID, header, 8);
            EDID[126] = 3;
        }
        for (i = 0; i < 127; i++) {
            sum = (uint8_t)(sum + EDID[b * 128 + i]);
        }
        EDID[b * 128 + 127] = (uint8_t)(0u - sum);
    }
}

/*---- the simulated machine ----*/

struct sim {
    uint64_t now;
    unsigned writes_elsewhere;      /* writes to anything but AUX, GMBUS and the gate */

    /* AUX */
    uint32_t ctl, data[5];
    bool     present, stuck;
    unsigned defer_left, i2c_defer_left, short_reads, timeouts_left;
    unsigned segment, offset;
    bool     segment_nack;          /* a monitor without E-DDC */
    uint8_t  dpcd[16];

    /* GMBUS */
    uint32_t g0, g1, gate, g2_satoer;
    bool     g_active, g_wait;
    unsigned g_left, g_at;
    bool     ddc_present, g_never_ready;
};

static void sim_i2c_stop(struct sim *s)
{
    if (!broken) {
        s->segment = 0;             /* E-DDC: the segment pointer resets at a STOP */
    }
}

/* What the sink answers to one AUX request: the reply bytes into `rx`. */
static unsigned sink(struct sim *s, const uint8_t *tx, unsigned n, uint8_t *rx)
{
    unsigned request = tx[0] >> 4;
    uint32_t addr = ((uint32_t)(tx[0] & 0xf) << 16) | ((uint32_t)tx[1] << 8) | tx[2];
    bool bare = n == 3;
    unsigned size = bare ? 0 : tx[3] + 1u, i;

    if (request == IGPU_AUX_NATIVE_READ) {
        if (s->defer_left) {
            s->defer_left--;
            rx[0] = 0x20;           /* native DEFER */
            return 1;
        }
        rx[0] = 0x00;
        for (i = 0; i < size; i++) {
            rx[1 + i] = addr + i < 16 ? s->dpcd[addr + i] : 0;
        }
        return 1 + size;
    }

    /* I2C over AUX. */
    if (s->i2c_defer_left && !bare) {
        s->i2c_defer_left--;
        rx[0] = 0x80;               /* native ACK, I2C DEFER */
        return 1;
    }

    if (addr == IGPU_EDID_SEGMENT_ADDR && s->segment_nack) {
        rx[0] = 0x40;               /* I2C NACK */
        return 1;
    }

    if (addr != IGPU_EDID_SEGMENT_ADDR && addr != IGPU_EDID_ADDR) {
        rx[0] = 0x40;
        return 1;
    }

    if (bare) {
        if ((request & IGPU_AUX_I2C_MOT) == 0) {
            sim_i2c_stop(s);
        }
        rx[0] = 0x00;
        return 1;
    }

    if ((request & ~IGPU_AUX_I2C_MOT) == IGPU_AUX_I2C_WRITE) {
        if (addr == IGPU_EDID_SEGMENT_ADDR) {
            s->segment = tx[4];
        } else {
            s->offset = tx[4];
        }
        rx[0] = 0x00;
        return 1;
    }

    /* A read from 50h: at most 8 bytes when it answers short. */
    if (s->short_reads && size > 8) {
        s->short_reads--;
        size = 8;
    }
    rx[0] = 0x00;
    for (i = 0; i < size; i++) {
        rx[1 + i] = EDID[(s->segment * 256u + s->offset) % sizeof EDID];
        s->offset = (s->offset + 1u) & 0xffu;
    }
    return 1 + size;
}

static void aux_go(struct sim *s, uint32_t v)
{
    uint8_t tx[20], rx[20];
    unsigned n = (v >> IGPU_AUX_SIZE_SHIFT) & 0x1f, i, got;

    if (s->stuck) {
        s->ctl = v;                 /* busy for ever */
        return;
    }
    for (i = 0; i < n; i++) {
        tx[i] = (uint8_t)(s->data[i / 4] >> ((3 - i % 4) * 8));
    }
    s->now += 300;                  /* a transaction's time on the wire, about */

    if (!s->present || s->timeouts_left) {
        if (s->timeouts_left) {
            s->timeouts_left--;
        }
        s->now += 1600;
        /* The status bits the send word carried were written one to clear
         * them; what the hardware sets is its own. */
        s->ctl = (v & ~IGPU_AUX_SEND_BUSY & ~IGPU_AUX_SIZE_MASK & ~IGPU_AUX_RECEIVE_ERROR)
               | IGPU_AUX_DONE | IGPU_AUX_TIME_OUT_ERROR;
        return;
    }

    memset(rx, 0, sizeof rx);
    got = sink(s, tx, n, rx);
    memset(s->data, 0, sizeof s->data);
    for (i = 0; i < got; i++) {
        s->data[i / 4] |= (uint32_t)rx[i] << ((3 - i % 4) * 8);
    }
    s->ctl = (v & ~IGPU_AUX_SEND_BUSY & ~IGPU_AUX_SIZE_MASK & ~IGPU_AUX_TIME_OUT_ERROR
                & ~IGPU_AUX_RECEIVE_ERROR)
           | IGPU_AUX_DONE | (got << IGPU_AUX_SIZE_SHIFT);
}

static void gmbus_cmd(struct sim *s, uint32_t v)
{
    unsigned addr = (v >> 1) & 0x7f, count = (v >> 16) & 0x1ff, cycle = (v >> 25) & 7;

    if (v & IGPU_GMBUS_SW_CLR_INT) {
        s->g2_satoer = 0;
        s->g_active = false;
        return;
    }
    if (!(v & IGPU_GMBUS_SW_RDY)) {
        return;
    }
    if (cycle & 4) {                /* STOP */
        sim_i2c_stop(s);
        s->g_active = s->g_wait = false;
        return;
    }

    s->g_active = true;
    s->g_wait = false;

    if (!s->ddc_present || (addr == IGPU_EDID_SEGMENT_ADDR && s->segment_nack)
        || (addr != IGPU_EDID_ADDR && addr != IGPU_EDID_SEGMENT_ADDR)) {
        s->g2_satoer = IGPU_GMBUS_SATOER;
        return;
    }

    if ((v & 1) == 0) {             /* a write: its byte is in GMBUS3 already */
        uint8_t b = (uint8_t)s->g1;

        if (addr == IGPU_EDID_SEGMENT_ADDR) {
            s->segment = b;
        }
        s->now += 100;
        s->g_wait = true;
        return;
    }

    if (cycle & 2) {
        s->offset = (v >> 8) & 0xff;
    }
    s->g_left = count;
    s->g_at = 0;
}

static uint32_t sim_read(void *ctx, uint32_t off)
{
    struct sim *s = ctx;

    s->now += 1;

    if (off == IGPU_AUX_CH_CTL_A + 0x100) {
        return s->ctl;
    }
    if (off >= IGPU_AUX_CH_DATA1_A + 0x100 && off < IGPU_AUX_CH_DATA1_A + 0x100 + 20) {
        return s->data[(off - IGPU_AUX_CH_DATA1_A - 0x100) / 4];
    }
    if (off == IGPU_GMBUS2) {
        uint32_t v = s->g2_satoer | (s->g_active ? IGPU_GMBUS_ACTIVE : 0);

        if (s->g_left > 0 && !s->g_never_ready) {
            v |= IGPU_GMBUS_HW_RDY;
        }
        if (s->g_wait) {
            v |= IGPU_GMBUS_HW_WAIT;
        }
        return v;
    }
    if (off == IGPU_GMBUS3) {
        uint32_t v = 0;
        unsigned i;

        for (i = 0; i < 4 && s->g_left > 0; i++, s->g_left--) {
            v |= (uint32_t)EDID[(s->segment * 256u + s->offset) % sizeof EDID] << (8 * i);
            s->offset = (s->offset + 1u) & 0xffu;
        }
        s->now += 360;              /* four bytes at 100 kHz */
        if (s->g_left == 0) {
            s->g_wait = true;
        }
        return v;
    }
    if (off == IGPU_SOUTH_DSPCLK_GATE_D) {
        return s->gate;
    }
    return 0;
}

static void sim_write(void *ctx, uint32_t off, uint32_t v)
{
    struct sim *s = ctx;

    if (off == IGPU_AUX_CH_CTL_A + 0x100) {
        if (v & IGPU_AUX_SEND_BUSY) {
            aux_go(s, v);
        } else {
            s->ctl &= ~(v & (IGPU_AUX_DONE | IGPU_AUX_TIME_OUT_ERROR | IGPU_AUX_RECEIVE_ERROR));
        }
    } else if (off >= IGPU_AUX_CH_DATA1_A + 0x100 && off < IGPU_AUX_CH_DATA1_A + 0x100 + 20) {
        s->data[(off - IGPU_AUX_CH_DATA1_A - 0x100) / 4] = v;
    } else if (off == IGPU_GMBUS0) {
        s->g0 = v;
        if (v == 0) {
            s->g_active = false;
        }
    } else if (off == IGPU_GMBUS1) {
        gmbus_cmd(s, v);
    } else if (off == IGPU_GMBUS3) {
        s->g1 = v;
    } else if (off == IGPU_SOUTH_DSPCLK_GATE_D) {
        s->gate = v;
    } else {
        s->writes_elsewhere++;
    }
}

static uint64_t sim_now(void *ctx)
{
    return ((struct sim *)ctx)->now;
}

static void sim_wait(void *ctx, unsigned us)
{
    ((struct sim *)ctx)->now += us;
}

static void sim_init(struct sim *s)
{
    unsigned i;

    memset(s, 0, sizeof *s);
    s->now = 1000000;
    s->present = s->ddc_present = true;
    s->gate = 0x12345678u & ~IGPU_PCH_GMBUS_GATE_DISABLE;
    for (i = 0; i < 16; i++) {
        s->dpcd[i] = (uint8_t)(0x12 + i);
    }
}

static struct igpu_edid E;

static bool over_aux(struct sim *s)
{
    struct igpu_io io = { s, sim_read, sim_write, sim_now, sim_wait };

    return igpu_edid_over_aux(&io, 1, &E);
}

static bool over_gmbus(struct sim *s)
{
    struct igpu_io io = { s, sim_read, sim_write, sim_now, sim_wait };

    return igpu_edid_over_gmbus(&io, igpu_gmbus_pin(1), &E);
}

/*---- the checks ----*/

static void arithmetic(void)
{
    uint8_t tx[20], b[4] = { 0x12, 0x34, 0x56, 0x78 }, back[4];
    unsigned rx, seg, off;
    uint8_t one = 0x80;

    /* Offsets: `_DPA_AUX_CH_CTL` 0x64010, B 0x64110, DATA1 0x64014. */
    check(igpu_aux_ctl_at(0) == want32(0x64010u), "AUX A's control is at 0x64010");
    check(igpu_aux_ctl_at(1) == 0x64110u, "AUX B's control is at 0x64110");
    check(igpu_aux_data_at(1, 0) == 0x64114u && igpu_aux_data_at(1, 4) == 0x64124u,
          "AUX B's five data registers are 0x64114 to 0x64124");
    check(igpu_aux_channel(4) == 0 && igpu_aux_channel(2) == 2, "DDI E takes AUX A; C takes C");

    /* skl_get_aux_send_ctl for four bytes, less interrupt 29: busy 31,
     * done 30, timeout error 28, timeout 27:26 = 3, receive error 25, size
     * 4 in 24:20, fast-wake sync 17 in 9:5, sync 31 in 4:0 - 0xDE40023F. */
    check(igpu_aux_send_ctl(4) == want32(0xDE40023Fu), "the control word for four bytes is 0xDE40023F");
    check(igpu_aux_status_bytes(0x41100000u) == 17, "a status's size field says 17");

    check(igpu_aux_pack(b, 4) == want32(0x12345678u), "four bytes pack first-in-the-top");
    check(igpu_aux_pack(b, 3) == 0x12345600u, "three bytes leave the low byte empty");
    igpu_aux_unpack(0xA1B2C3D4u, back, 4);
    check(back[0] == 0xA1 && back[3] == 0xD4, "a data register unpacks first-from-the-top");

    /* An I2C read with MOT of sixteen bytes at 50h: 0x50 0x00 0x50 0x0F. */
    check(igpu_aux_request(tx, IGPU_AUX_I2C_READ | IGPU_AUX_I2C_MOT, 0x50, 0, 16, &rx) == 4
          && tx[0] == 0x50 && tx[1] == 0 && tx[2] == 0x50 && tx[3] == 0x0F && rx == 17,
          "an I2C-over-AUX read of 16 bytes is 50 00 50 0F, 17 back");
    check(igpu_aux_request(tx, IGPU_AUX_I2C_WRITE | IGPU_AUX_I2C_MOT, 0x50, 0, 0, &rx) == 3
          && tx[0] == 0x40 && rx == 2, "a bare-address write is three bytes, 40 00 50");
    check(igpu_aux_request(tx, IGPU_AUX_I2C_WRITE | IGPU_AUX_I2C_MOT, 0x50, &one, 1, &rx) == 5
          && tx[3] == 0 && tx[4] == 0x80, "the offset written is 40 00 50 00 80");
    check(igpu_aux_request(tx, IGPU_AUX_NATIVE_READ, 0x2200, 0, 16, &rx) == 4
          && tx[0] == 0x90 && tx[1] == 0x22 && tx[2] == 0x00 && tx[3] == 0x0F,
          "a DPCD read at 2200h is 90 22 00 0F");
    check(igpu_aux_request(tx, IGPU_AUX_I2C_READ, 0x50, 0, 17, &rx) == 0, "seventeen bytes are refused");

    check(igpu_aux_reply(0x00, true) == IGPU_AUX_ACK, "00 is an ACK");
    check(igpu_aux_reply(0x10, true) == IGPU_AUX_NACK, "10 is a native NACK");
    check(igpu_aux_reply(0x20, false) == IGPU_AUX_DEFER, "20 is a native DEFER");
    check(igpu_aux_reply(0x40, true) == IGPU_AUX_I2C_NACK, "40 is an I2C NACK");
    check(igpu_aux_reply(0x80, true) == IGPU_AUX_I2C_DEFER, "80 is an I2C DEFER");
    check(igpu_aux_reply(0x40, false) == IGPU_AUX_ACK, "a native read ignores the I2C bits");
    check(igpu_aux_reply(0x30, true) == IGPU_AUX_BAD, "30 is no reply DRM names");

    /* GMBUS: 0xc0000 + 0x5100..; pins B 5, C 4, D 6. */
    check(IGPU_GMBUS0 == 0xc5100u && IGPU_GMBUS3 == 0xc510cu && IGPU_GMBUS5 == 0xc5120u,
          "GMBUS0, 3 and 5 are at 0xc5100, 0xc510c, 0xc5120");
    check(igpu_gmbus_pin(1) == 5 && igpu_gmbus_pin(2) == 4 && igpu_gmbus_pin(3) == 6
          && igpu_gmbus_pin(0) == 0 && igpu_gmbus_pin(4) == 0, "DDC pins: B 5, C 4, D 6, none for A and E");
    /* Indexed read of 128 at 50h from offset 80h: index and wait cycles
     * 3 << 25, count 128 << 16, index 0x80 << 8, address 0xA0, read,
     * software ready - 0x468080A1. */
    check(igpu_gmbus1_read(0x50, 128, true, 0x80) == want32(0x468080A1u), "GMBUS1 for block 1 is 0x468080A1");
    check(igpu_gmbus1_write(0x30, 1) == 0x42010060u, "GMBUS1 for the segment is 0x42010060");
    check(igpu_gmbus_pack(b, 4) == 0x78563412u, "GMBUS3 packs first-in-the-low-byte");

    igpu_edid_place(3, &seg, &off);
    check(seg == 1 && off == 128, "block 3 is segment 1, offset 128");
    igpu_edid_place(1, &seg, &off);
    check(seg == 0 && off == 128, "block 1 is segment 0, offset 128");
    check(igpu_edid_blocks(0) == 1 && igpu_edid_blocks(3) == 4 && igpu_edid_blocks(200) == 4,
          "blocks read: the count and one, four at most");

    check(igpu_aux_unpowered(1, 0, 0, 0) != NULL, "AUX B with power well 2 off is refused");
    check(igpu_aux_unpowered(1, 0, IGPU_PW2_STATE, 0) == NULL, "AUX B with power well 2 on is asked");
    check(igpu_aux_unpowered(0, 0, 0, 0) == NULL, "AUX A needs no power well 2");
    check(igpu_aux_unpowered(0, 0, 0, 2) != NULL, "DC6 allowed refuses even AUX A");
}

static void sequences(void)
{
    struct sim s;
    bool ok;

    make_edid();

    /* A DisplayPort monitor answering everything. */
    sim_init(&s);
    ok = over_aux(&s);
    check(ok && E.blocks == 4 && memcmp(E.bytes, EDID, 512) == 0,
          "AUX: four blocks read, every byte the monitor's");
    check(E.dpcd_ok && E.dpcd[0] == 0x12 && E.dpcd[15] == 0x21, "AUX: the DPCD's sixteen bytes");
    check(E.elapsed_us < IGPU_EDID_BUDGET_US, "AUX: inside the budget");
    check(s.writes_elsewhere == 0, "AUX: nothing written but the channel's registers");
    check((s.ctl & (IGPU_AUX_DONE | IGPU_AUX_TIME_OUT_ERROR | IGPU_AUX_RECEIVE_ERROR)) == 0,
          "AUX: the status bits left cleared");
    check(s.segment == 0, "AUX: the I2C bus let go with a STOP");

    /* DEFERs, native and I2C, and short replies. */
    sim_init(&s);
    s.defer_left = 3;
    s.i2c_defer_left = 5;
    s.short_reads = 4;
    ok = over_aux(&s);
    check(ok && E.blocks == 4 && memcmp(E.bytes, EDID, 512) == 0,
          "AUX: DEFERs and short replies, still every byte");
    check(E.defers == 8, "AUX: eight DEFERs counted");

    /* Timeouts the retries ride over. */
    sim_init(&s);
    s.timeouts_left = 3;
    ok = over_aux(&s);
    check(ok && memcmp(E.bytes, EDID, 512) == 0, "AUX: three timeouts, then every byte");

    /* No sink at all. */
    sim_init(&s);
    s.present = false;
    ok = over_aux(&s);
    check(!ok && E.blocks == 0 && E.why != NULL, "AUX: nobody there - refused, with a reason");
    check(E.elapsed_us < 50000, "AUX: nobody there - given up in under 50 ms");

    /* A channel that never finishes. */
    sim_init(&s);
    s.stuck = true;
    ok = over_aux(&s);
    check(!ok && E.elapsed_us <= IGPU_EDID_BUDGET_US + 20000, "AUX: stuck busy - given up inside the budget");

    /* A monitor without E-DDC: the base block and the first extension
     * come, the segment write is refused, and what came is kept. */
    sim_init(&s);
    s.segment_nack = true;
    ok = over_aux(&s);
    check(ok && E.blocks == 2 && E.failed_block == 2 && memcmp(E.bytes, EDID, 256) == 0,
          "AUX: no segment pointer - two blocks kept, block 2 said");

    /* An HDMI monitor on GMBUS. */
    sim_init(&s);
    ok = over_gmbus(&s);
    check(ok && E.blocks == 4 && memcmp(E.bytes, EDID, 512) == 0,
          "GMBUS: four blocks read, every byte the monitor's");
    check(s.gate == (0x12345678u & ~IGPU_PCH_GMBUS_GATE_DISABLE), "GMBUS: the clock gating put back");
    check(s.g0 == 0 && !s.g_active, "GMBUS: let go after");
    check(s.writes_elsewhere == 0, "GMBUS: nothing written but GMBUS and the gate");
    check(E.elapsed_us < IGPU_EDID_BUDGET_US, "GMBUS: inside the budget");

    /* Nobody on the DDC pins. */
    sim_init(&s);
    s.ddc_present = false;
    ok = over_gmbus(&s);
    check(!ok && E.why != NULL && E.retries == 1, "GMBUS: no monitor - refused after one more try");
    check(s.g0 == 0, "GMBUS: let go after a NAK");

    /* A controller that never says ready. */
    sim_init(&s);
    s.g_never_ready = true;
    ok = over_gmbus(&s);
    check(!ok && E.elapsed_us <= IGPU_EDID_BUDGET_US + 60000, "GMBUS: never ready - given up inside the budget");
    check(s.gate == (0x12345678u & ~IGPU_PCH_GMBUS_GATE_DISABLE), "GMBUS: the gating put back after a failure");
}

int main(void)
{
    broken = getenv("IGPUAUXTEST_BROKEN") != NULL;

    arithmetic();
    sequences();

    printf("test_intelgpu_aux: %d checks, %d failed\n", checks, failed);
    return failed == 0 ? 0 : 1;
}
