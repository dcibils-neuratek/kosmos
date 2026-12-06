/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The AUX channel's and GMBUS's arithmetic (`docs/displaymodes.md` D3):
 * `intelgpu_aux.h` says what each piece is and which i915 function it
 * follows. No hardware here, so `tools/test_intelgpu_aux.c` holds it on
 * the Mac.
 */

#include "intelgpu_aux.h"

unsigned igpu_aux_channel(unsigned port)
{
    /* `default_aux_ch`: "SKL has DDI E but no AUX E". */
    return port == 4u ? 0u : port;
}

const char *igpu_aux_channel_name(unsigned channel)
{
    static const char *const names[] = { "AUX A", "AUX B", "AUX C", "AUX D" };

    return channel < 4u ? names[channel] : "AUX ?";
}

uint32_t igpu_aux_ctl_at(unsigned channel)
{
    return IGPU_AUX_CH_CTL_A + channel * IGPU_AUX_CH_STRIDE;
}

uint32_t igpu_aux_data_at(unsigned channel, unsigned index)
{
    return IGPU_AUX_CH_DATA1_A + channel * IGPU_AUX_CH_STRIDE + index * 4u;
}

uint32_t igpu_aux_send_ctl(unsigned send_bytes)
{
    const unsigned sync = 16u + 16u;        /* intel_dp_aux_sync_len */
    const unsigned fw_sync = 10u + 8u;      /* intel_dp_aux_fw_sync_len, without the quirk */

    /* i915 also sets IGPU_AUX_INTERRUPT, to be woken when it is done; this
     * driver polls and serves no display interrupt, so it leaves it out
     * rather than ask for one nobody would clear. */
    return IGPU_AUX_SEND_BUSY | IGPU_AUX_DONE | IGPU_AUX_TIME_OUT_ERROR
         | IGPU_AUX_TIME_OUT_MAX | IGPU_AUX_RECEIVE_ERROR
         | ((send_bytes << IGPU_AUX_SIZE_SHIFT) & IGPU_AUX_SIZE_MASK)
         | (((fw_sync - 1u) & 0x1fu) << 5)  /* DP_AUX_CH_CTL_FW_SYNC_PULSE_SKL, 9:5 */
         | ((sync - 1u) & 0x1fu);           /* DP_AUX_CH_CTL_SYNC_PULSE_SKL, 4:0 */
}

unsigned igpu_aux_status_bytes(uint32_t status)
{
    return (status & IGPU_AUX_SIZE_MASK) >> IGPU_AUX_SIZE_SHIFT;
}

uint32_t igpu_aux_pack(const uint8_t *src, unsigned bytes)
{
    uint32_t v = 0;
    unsigned i;

    if (bytes > 4u) {
        bytes = 4u;
    }

    for (i = 0; i < bytes; i++) {
        v |= (uint32_t)src[i] << ((3u - i) * 8u);
    }

    return v;
}

void igpu_aux_unpack(uint32_t v, uint8_t *dst, unsigned bytes)
{
    unsigned i;

    if (bytes > 4u) {
        bytes = 4u;
    }

    for (i = 0; i < bytes; i++) {
        dst[i] = (uint8_t)(v >> ((3u - i) * 8u));
    }
}

unsigned igpu_aux_request(uint8_t tx[IGPU_AUX_MSG_MAX], unsigned request, uint32_t address,
                          const uint8_t *data, unsigned size, unsigned *rx_bytes)
{
    const bool write = (request & ~IGPU_AUX_I2C_MOT) == IGPU_AUX_I2C_WRITE
                    || (request & ~IGPU_AUX_I2C_MOT) == IGPU_AUX_NATIVE_WRITE;
    unsigned i;

    if (size > IGPU_AUX_PAYLOAD_MAX || (write && size != 0 && data == 0)) {
        return 0;
    }

    /* `intel_dp_aux_header`. */
    tx[0] = (uint8_t)((request << 4) | ((address >> 16) & 0xfu));
    tx[1] = (uint8_t)(address >> 8);
    tx[2] = (uint8_t)address;
    tx[3] = (uint8_t)(size - 1u);           /* not sent for a bare address */

    if (write) {
        for (i = 0; i < size; i++) {
            tx[4 + i] = data[i];
        }

        *rx_bytes = 2u;                     /* the reply, and a short write's count */
        return size != 0 ? 4u + size : 3u;
    }

    *rx_bytes = size + 1u;
    return size != 0 ? 4u : 3u;
}

enum igpu_aux_reply igpu_aux_reply(uint8_t first, bool i2c)
{
    const unsigned r = first >> 4;

    switch (r & 0x3u) {                     /* DP_AUX_NATIVE_REPLY_MASK */
    case 0x0u:
        break;
    case 0x1u:
        return IGPU_AUX_NACK;
    case 0x2u:
        return IGPU_AUX_DEFER;
    default:
        return IGPU_AUX_BAD;
    }

    if (!i2c) {
        return IGPU_AUX_ACK;
    }

    switch ((r >> 2) & 0x3u) {              /* DP_AUX_I2C_REPLY_MASK */
    case 0x0u:
        return IGPU_AUX_ACK;
    case 0x1u:
        return IGPU_AUX_I2C_NACK;
    case 0x2u:
        return IGPU_AUX_I2C_DEFER;
    default:
        return IGPU_AUX_BAD;
    }
}

const char *igpu_aux_reply_name(enum igpu_aux_reply r)
{
    switch (r) {
    case IGPU_AUX_ACK:       return "ACK";
    case IGPU_AUX_NACK:      return "native NACK";
    case IGPU_AUX_DEFER:     return "native DEFER";
    case IGPU_AUX_I2C_NACK:  return "I2C NACK";
    case IGPU_AUX_I2C_DEFER: return "I2C DEFER";
    default:                 return "a reply DRM does not name";
    }
}

unsigned igpu_gmbus_pin(unsigned port)
{
    switch (port) {
    case 1u: return 5u;                     /* GMBUS_PIN_DPB */
    case 2u: return 4u;                     /* GMBUS_PIN_DPC */
    case 3u: return 6u;                     /* GMBUS_PIN_DPD */
    default: return 0u;
    }
}

uint32_t igpu_gmbus0(unsigned pin)
{
    return (pin & 0x7u) | IGPU_GMBUS_RATE_100KHZ;
}

uint32_t igpu_gmbus1_read(unsigned addr, unsigned count, bool indexed, unsigned index)
{
    uint32_t v = IGPU_GMBUS_CYCLE_WAIT | ((uint32_t)(count & 0x1ffu) << IGPU_GMBUS_COUNT_SHIFT)
               | ((uint32_t)(addr & 0x7fu) << IGPU_GMBUS_ADDR_SHIFT) | IGPU_GMBUS_READ
               | IGPU_GMBUS_SW_RDY;

    if (indexed) {
        v |= IGPU_GMBUS_CYCLE_INDEX | ((uint32_t)(index & 0xffu) << IGPU_GMBUS_INDEX_SHIFT);
    }

    return v;
}

uint32_t igpu_gmbus1_write(unsigned addr, unsigned count)
{
    return IGPU_GMBUS_CYCLE_WAIT | ((uint32_t)(count & 0x1ffu) << IGPU_GMBUS_COUNT_SHIFT)
         | ((uint32_t)(addr & 0x7fu) << IGPU_GMBUS_ADDR_SHIFT) | IGPU_GMBUS_SW_RDY;
}

void igpu_gmbus_unpack(uint32_t v, uint8_t *dst, unsigned bytes)
{
    unsigned i;

    for (i = 0; i < bytes && i < 4u; i++) {
        dst[i] = (uint8_t)(v >> (8u * i));
    }
}

uint32_t igpu_gmbus_pack(const uint8_t *src, unsigned bytes)
{
    uint32_t v = 0;
    unsigned i;

    for (i = 0; i < bytes && i < 4u; i++) {
        v |= (uint32_t)src[i] << (8u * i);
    }

    return v;
}

void igpu_edid_place(unsigned block, unsigned *segment, unsigned *offset)
{
    *segment = block >> 1;
    *offset = (block * 128u) & 0xffu;
}

unsigned igpu_edid_blocks(unsigned extensions)
{
    return extensions + 1u > IGPU_EDID_BLOCKS_MAX ? IGPU_EDID_BLOCKS_MAX : extensions + 1u;
}

const char *igpu_aux_unpowered(unsigned channel, uint32_t pwr_ctl1, uint32_t pwr_ctl2,
                               uint32_t dc_state)
{
    if (dc_state == 0xFFFFFFFFu || pwr_ctl1 == 0xFFFFFFFFu || pwr_ctl2 == 0xFFFFFFFFu) {
        return "the power registers do not answer";
    }

    if ((dc_state & IGPU_DC_STATE_DC5_DC6) != 0) {
        return "DC5 or DC6 is allowed, and the DMC may power the channel off";
    }

    if (channel != 0u && ((pwr_ctl1 | pwr_ctl2) & IGPU_PW2_STATE) == 0) {
        return "power well 2, which holds AUX B to D, is off";
    }

    return 0;
}

/*==========================================================================
 * The reads, end to end.
 *========================================================================*/

/* Errors inside the sequence, i915's names for them in the comments. */
enum {
    X_OK = 0,
    X_BUSY = -1,        /* -EBUSY: not started, not done, or a size forbidden */
    X_TIMEOUT = -2,     /* -ETIMEDOUT: the sink did not answer - not there */
    X_RECEIVE = -3,     /* -EIO: the reply arrived garbled */
    X_REFUSED = -4,     /* -EREMOTEIO: a NACK, or too many DEFERs */
    X_DEADLINE = -5,    /* the whole read's budget spent */
    X_NOBODY = -6,      /* -ENXIO: GMBUS saw no acknowledgement */
};

struct run {
    const struct igpu_io *io;
    struct igpu_edid     *out;
    uint64_t              start;
};

static uint32_t rd(struct run *r, uint32_t offset)
{
    return r->io->read(r->io->ctx, offset);
}

static void wr(struct run *r, uint32_t offset, uint32_t value)
{
    r->io->write(r->io->ctx, offset, value);
}

static bool spent(struct run *r)
{
    return r->io->now_us(r->io->ctx) - r->start >= IGPU_EDID_BUDGET_US;
}

static void pause_us(struct run *r, unsigned us)
{
    r->io->wait_us(r->io->ctx, us);
}

/*
 * Polls `offset` until `(v & mask) != 0` is `want`, for at most `limit_us`
 * and never past the budget, a 2 us pause between reads - `wait_for_us`'s
 * first interval in i915. Answers whether it came; the last value read in
 * `*seen`.
 */
static bool poll(struct run *r, uint32_t offset, uint32_t mask, bool want, unsigned limit_us,
                 uint32_t *seen)
{
    const uint64_t until = r->io->now_us(r->io->ctx) + limit_us;

    for (;;) {
        *seen = rd(r, offset);

        if (((*seen & mask) != 0) == want) {
            return true;
        }

        if (r->io->now_us(r->io->ctx) >= until || spent(r)) {
            return false;
        }

        pause_us(r, 2u);
    }
}

/*---- AUX ----*/

/*
 * One AUX transaction (`intel_dp_aux_xfer`): the channel let go by whoever
 * had it, the request in the data registers, sent, waited for, its status
 * bits cleared, and up to five tries on a timeout or a garbled reply - "must
 * try at least 3 times according to DP spec". Answers the reply's bytes,
 * at most `rx_size`, or an X_ error.
 */
static int aux_xfer(struct run *r, unsigned ch, const uint8_t *tx, unsigned tx_bytes,
                    uint8_t *rx, unsigned rx_size)
{
    const uint32_t ctl = igpu_aux_ctl_at(ch);
    uint32_t status = 0;
    unsigned i, n, tries;

    for (tries = 0; tries < 3; tries++) {
        status = rd(r, ctl);
        if ((status & IGPU_AUX_SEND_BUSY) == 0) {
            break;
        }
        pause_us(r, 1000u);                 /* msleep(1) */
    }

    if (tries == 3) {
        r->out->last_status = status;
        return X_BUSY;
    }

    for (tries = 0; tries < 5; tries++) {
        if (spent(r)) {
            return X_DEADLINE;
        }

        for (i = 0; i < tx_bytes; i += 4u) {
            wr(r, igpu_aux_data_at(ch, i >> 2), igpu_aux_pack(tx + i, tx_bytes - i));
        }

        wr(r, ctl, igpu_aux_send_ctl(tx_bytes));
        r->out->transactions++;

        /* `intel_dp_aux_wait_done`: busy clear within 10 ms. */
        (void)poll(r, ctl, IGPU_AUX_SEND_BUSY, false, 10000u, &status);
        r->out->last_status = status;

        if (status & IGPU_AUX_SEND_BUSY) {
            /* Never finished: the hardware's own timeout is 1.6 ms, so this
             * is a channel that is not working. Nothing is written to it
             * while it says busy. */
            return X_BUSY;
        }

        /* "Clear done status and any errors": the bits are written one. */
        wr(r, ctl, status | IGPU_AUX_DONE | IGPU_AUX_TIME_OUT_ERROR | IGPU_AUX_RECEIVE_ERROR);

        if (status & IGPU_AUX_TIME_OUT_ERROR) {
            r->out->retries++;
            continue;                       /* the timeout already waited 400 us */
        }

        if (status & IGPU_AUX_RECEIVE_ERROR) {
            r->out->retries++;
            pause_us(r, 400u);              /* DP CTS 4.2.1.1: 400 us after an error */
            continue;
        }

        if (status & IGPU_AUX_DONE) {
            break;
        }
    }

    if ((status & IGPU_AUX_DONE) == 0) {
        return X_BUSY;
    }
    if (status & IGPU_AUX_RECEIVE_ERROR) {
        return X_RECEIVE;
    }
    if (status & IGPU_AUX_TIME_OUT_ERROR) {
        return X_TIMEOUT;
    }

    /* "Message sizes of 0 or >20 are not allowed." */
    n = igpu_aux_status_bytes(status);
    if (n == 0 || n > IGPU_AUX_MSG_MAX) {
        return X_BUSY;
    }
    if (n > rx_size) {
        n = rx_size;
    }

    for (i = 0; i < n; i += 4u) {
        igpu_aux_unpack(rd(r, igpu_aux_data_at(ch, i >> 2)), rx + i, n - i);
    }

    return (int)n;
}

/*
 * One message - a bare address, a chunk of data, a DPCD read - asked until
 * acknowledged (`drm_dp_i2c_do_msg` for I2C: seven tries at least and one
 * more for each I2C DEFER up to seven; `drm_dp_dpcd_access` for native: 32,
 * on a DEFER). A busy channel is tried again within the same count, as DRM
 * does on -EBUSY. Answers the payload's bytes, or an X_ error.
 */
static int aux_msg(struct run *r, unsigned ch, unsigned request, uint32_t address,
                   uint8_t *data, unsigned size)
{
    const bool i2c = (request & IGPU_AUX_NATIVE_WRITE) == 0;
    const bool read = (request & ~IGPU_AUX_I2C_MOT) == IGPU_AUX_I2C_READ
                   || request == IGPU_AUX_NATIVE_READ;
    unsigned tries = i2c ? 7u : 32u, extra = 0, attempt;
    uint8_t tx[IGPU_AUX_MSG_MAX], rx[IGPU_AUX_MSG_MAX];
    unsigned tx_bytes, rx_bytes = 0;

    tx_bytes = igpu_aux_request(tx, request, address, data, size, &rx_bytes);
    if (tx_bytes == 0) {
        return X_REFUSED;
    }

    for (attempt = 0; attempt < tries + extra; attempt++) {
        int got = aux_xfer(r, ch, tx, tx_bytes, rx, rx_bytes);

        if (got == X_BUSY) {
            r->out->retries++;
            continue;
        }
        if (got < 0) {
            return got;
        }

        switch (igpu_aux_reply(rx[0], i2c)) {
        case IGPU_AUX_ACK:
            if (read) {
                unsigned i;

                for (i = 1; i < (unsigned)got && i - 1 < size; i++) {
                    data[i - 1] = rx[i];
                }
                return got - 1;
            }
            /* A write's second byte, when sent, is how many were taken. */
            return got > 1 && rx[1] < size ? (int)rx[1] : (int)size;
        case IGPU_AUX_DEFER:
            r->out->defers++;
            pause_us(r, i2c ? 500u : 400u); /* AUX_RETRY_INTERVAL; the DPCD's 400-500 us */
            continue;
        case IGPU_AUX_I2C_DEFER:
            r->out->defers++;
            if (extra < 7u) {
                extra++;
            }
            pause_us(r, 500u);
            continue;
        default:
            return X_REFUSED;               /* a NACK, native or I2C, or a reply unnamed */
        }
    }

    return X_REFUSED;                       /* "Too many retries, giving up" */
}

/*
 * One I2C message over AUX (`drm_dp_i2c_xfer`'s loop): a bare address to
 * start it, then its data sixteen bytes at a time - fewer when the sink
 * answers short, and the rest asked for again (`drm_dp_i2c_drain_msg`).
 * Every message keeps the I2C bus held (MOT); the caller closes it.
 */
static int aux_i2c_msg(struct run *r, unsigned ch, bool read, unsigned addr, uint8_t *buf,
                       unsigned len)
{
    const unsigned request = (read ? IGPU_AUX_I2C_READ : IGPU_AUX_I2C_WRITE) | IGPU_AUX_I2C_MOT;
    unsigned at = 0, chunk = IGPU_AUX_PAYLOAD_MAX;
    int got = aux_msg(r, ch, request, addr, 0, 0);

    if (got < 0) {
        return got;
    }

    while (at < len) {
        unsigned want = len - at < chunk ? len - at : chunk;
        unsigned left = want;
        unsigned took = want;

        while (left > 0) {
            got = aux_msg(r, ch, request, addr, buf + at, left);

            if (got <= 0) {
                return got == 0 ? X_REFUSED : got;  /* -EPROTO: an ACK with nothing */
            }
            if ((unsigned)got < left && (unsigned)got < took) {
                took = (unsigned)got;       /* "Partial I2C reply" */
            }
            at += (unsigned)got;
            left -= (unsigned)got;
        }

        chunk = took;                       /* smaller from now on, if it answered short */
    }

    return (int)len;
}

/* The bare address without MOT that lets the I2C bus go (`drm_dp_i2c_xfer`'s
 * last lines). Its answer does not matter, as in DRM. */
static void aux_i2c_stop(struct run *r, unsigned ch, bool read, unsigned addr)
{
    (void)aux_msg(r, ch, read ? IGPU_AUX_I2C_READ : IGPU_AUX_I2C_WRITE, addr, 0, 0);
}

static int aux_block(struct run *r, unsigned ch, unsigned block, uint8_t *to)
{
    unsigned segment, offset, tries;
    int got = X_REFUSED;

    igpu_edid_place(block, &segment, &offset);

    for (tries = 0; tries < 5; tries++) {   /* drm_do_probe_ddc_edid's five */
        uint8_t seg = (uint8_t)segment, off = (uint8_t)offset;

        got = 0;
        if (segment != 0) {
            got = aux_i2c_msg(r, ch, false, IGPU_EDID_SEGMENT_ADDR, &seg, 1);
        }
        if (got >= 0) {
            got = aux_i2c_msg(r, ch, false, IGPU_EDID_ADDR, &off, 1);
        }
        if (got >= 0) {
            got = aux_i2c_msg(r, ch, true, IGPU_EDID_ADDR, to, 128u);
        }

        aux_i2c_stop(r, ch, got >= 0, IGPU_EDID_ADDR);

        if (got >= 0 || got == X_DEADLINE || got == X_TIMEOUT) {
            break;                          /* a sink that never answers is not asked five times */
        }
        r->out->retries++;
    }

    return got;
}

/*---- GMBUS ----*/

/* `gmbus_wait`: the bit wanted, or SATOER - nobody acknowledged - within
 * 50 ms. */
static int gmbus_wait(struct run *r, uint32_t bit)
{
    uint32_t v = 0;
    bool came = poll(r, IGPU_GMBUS2, bit | IGPU_GMBUS_SATOER, true, 50000u, &v);

    r->out->last_status = v;

    if (v & IGPU_GMBUS_SATOER) {
        return X_NOBODY;
    }
    if (!came) {
        return spent(r) ? X_DEADLINE : X_TIMEOUT;
    }
    return X_OK;
}

/* `gmbus_wait_idle`: GMBUS_ACTIVE clear within 10 ms. */
static bool gmbus_idle(struct run *r)
{
    uint32_t v = 0;
    bool came = poll(r, IGPU_GMBUS2, IGPU_GMBUS_ACTIVE, false, 10000u, &v);

    r->out->last_status = v;
    return came;
}

/*
 * One block (`do_gmbus_xfer` over `drm_do_probe_ddc_edid`'s messages): the
 * segment written to 30h when it is not 0, then the offset and the read as
 * one indexed cycle, a STOP, and GMBUS let go. A NAK on the first message
 * is tried once more, as i915 does for passive adapters. A timeout is where
 * i915 falls back to bit-banging the pins; this does not, and says so.
 */
static int gmbus_block(struct run *r, unsigned pin, unsigned block, uint8_t *to)
{
    unsigned segment, offset, n, first_try = 1;
    int got;

    igpu_edid_place(block, &segment, &offset);

again:
    wr(r, IGPU_GMBUS0, igpu_gmbus0(pin));
    got = X_OK;

    if (segment != 0) {
        uint8_t seg = (uint8_t)segment;

        wr(r, IGPU_GMBUS3, igpu_gmbus_pack(&seg, 1));
        wr(r, IGPU_GMBUS1, igpu_gmbus1_write(IGPU_EDID_SEGMENT_ADDR, 1));
        r->out->transactions++;
        got = gmbus_wait(r, IGPU_GMBUS_HW_WAIT);
    }

    if (got == X_OK) {
        wr(r, IGPU_GMBUS1, igpu_gmbus1_read(IGPU_EDID_ADDR, 128u, true, offset));
        r->out->transactions++;

        for (n = 0; n < 128u && got == X_OK; n += 4u) {
            got = gmbus_wait(r, IGPU_GMBUS_HW_RDY);
            if (got == X_OK) {
                igpu_gmbus_unpack(rd(r, IGPU_GMBUS3), to + n, 128u - n < 4u ? 128u - n : 4u);
            }
        }

        if (got == X_OK) {
            got = gmbus_wait(r, IGPU_GMBUS_HW_WAIT);
        }
    }

    if (got == X_OK) {
        /* "Generate a STOP condition on the bus", then let it sleep. */
        wr(r, IGPU_GMBUS1, IGPU_GMBUS_CYCLE_STOP | IGPU_GMBUS_SW_RDY);
        if (!gmbus_idle(r)) {
            got = X_TIMEOUT;
        }
        wr(r, IGPU_GMBUS0, 0);
        return got == X_OK ? 128 : got;
    }

    if (got == X_NOBODY) {
        /* "Wait for bus to IDLE before clearing NAK", then the software
         * clear interrupt toggled, which resets the controller. */
        (void)gmbus_idle(r);
        wr(r, IGPU_GMBUS1, IGPU_GMBUS_SW_CLR_INT);
        wr(r, IGPU_GMBUS1, 0);
        wr(r, IGPU_GMBUS0, 0);

        if (first_try && !spent(r)) {
            first_try = 0;
            r->out->retries++;
            goto again;
        }
        return X_NOBODY;
    }

    wr(r, IGPU_GMBUS0, 0);                  /* a timeout: GMBUS let go */
    return got;
}

/*---- both ----*/

static const char *why_of(int err)
{
    switch (err) {
    case X_BUSY:     return "the AUX channel stayed busy";
    case X_TIMEOUT:  return "the monitor did not answer";
    case X_RECEIVE:  return "the replies arrived garbled";
    case X_REFUSED:  return "the monitor refused, or deferred too many times";
    case X_DEADLINE: return "the read ran out of time";
    case X_NOBODY:   return "nobody acknowledged address 50h on the DDC pins";
    default:         return "the read failed";
    }
}

static bool blocks(struct run *r, int (*one)(struct run *, unsigned, unsigned, uint8_t *),
                   unsigned which)
{
    unsigned want = 1, b;

    for (b = 0; b < want; b++) {
        int got = one(r, which, b, r->out->bytes + b * 128u);

        if (got < 0) {
            r->out->why = why_of(got);
            r->out->failed_block = b;
            break;
        }

        r->out->blocks = b + 1u;

        if (b == 0) {
            want = igpu_edid_blocks(r->out->bytes[126]);
        }
    }

    r->out->elapsed_us = (unsigned)(r->io->now_us(r->io->ctx) - r->start);
    return r->out->blocks > 0;
}

static void clear(struct igpu_edid *out)
{
    unsigned i;

    for (i = 0; i < sizeof out->bytes; i++) {
        out->bytes[i] = 0;
    }
    for (i = 0; i < IGPU_DPCD_CAPS; i++) {
        out->dpcd[i] = 0;
    }
    out->blocks = out->channel = out->pin = out->failed_block = 0;
    out->transactions = out->defers = out->retries = out->elapsed_us = 0;
    out->last_status = 0;
    out->why = 0;
    out->aux = out->dpcd_ok = false;
}

bool igpu_edid_over_aux(const struct igpu_io *io, unsigned channel, struct igpu_edid *out)
{
    struct run r = { io, out, io->now_us(io->ctx) };
    int got;

    clear(out);
    out->aux = true;
    out->channel = channel;

    if (channel > 3u) {
        out->why = "no such AUX channel";
        return false;
    }

    /* The receiver's capabilities first: one native read, and the cheapest
     * proof that a sink is there and talking. */
    got = aux_msg(&r, channel, IGPU_AUX_NATIVE_READ, 0x000u, out->dpcd, IGPU_DPCD_CAPS);
    out->dpcd_ok = got == (int)IGPU_DPCD_CAPS;

    if (got == X_TIMEOUT || got == X_DEADLINE || got == X_BUSY) {
        out->why = why_of(got);
        out->elapsed_us = (unsigned)(io->now_us(io->ctx) - r.start);
        return false;
    }

    return blocks(&r, aux_block, channel);
}

bool igpu_edid_over_gmbus(const struct igpu_io *io, unsigned pin, struct igpu_edid *out)
{
    struct run r = { io, out, io->now_us(io->ctx) };
    uint32_t gate;
    bool ok;

    clear(out);
    out->pin = pin;

    if (pin == 0 || pin > 7u) {
        out->why = "no GMBUS pin for this port";
        return false;
    }

    /* Display WA #0868, put back as it was found after. */
    gate = rd(&r, IGPU_SOUTH_DSPCLK_GATE_D);
    wr(&r, IGPU_SOUTH_DSPCLK_GATE_D, gate | IGPU_PCH_GMBUS_GATE_DISABLE);

    ok = blocks(&r, gmbus_block, pin);

    wr(&r, IGPU_SOUTH_DSPCLK_GATE_D, gate);
    return ok;
}
