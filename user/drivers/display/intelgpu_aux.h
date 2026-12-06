/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_DISPLAY_INTELGPU_AUX_H
#define KOSMOS_DRIVERS_DISPLAY_INTELGPU_AUX_H

/*
 * **Asking the monitor about itself** (`docs/displaymodes.md` D3): the
 * two ways a Gen9 display engine - Skylake, the M700's HD 530 - talks to
 * a monitor's EDID, as registers and bytes.
 *
 * - **DisplayPort's AUX channel**: a small request-and-reply bus on the
 *   cable beside the lanes. EDID is read over it as I2C wrapped in AUX
 *   ("I2C-over-AUX"): the same address 50h an HDMI monitor answers on,
 *   sixteen bytes a transaction at most.
 * - **GMBUS**: the PCH's I2C controller, wired to an HDMI or DVI port's
 *   DDC pins, which reads the EDID at 50h directly.
 *
 * This file is both, whole - which register, which bits, how a request is
 * packed and a reply read, and the sequence of transactions that reads a
 * block, with its retries and its deadline - with no hardware and no
 * system call of its own: the registers and the clock are handed in
 * (`struct igpu_io`, below), so `tools/test_intelgpu_aux.c` holds it on
 * the Mac against a simulated monitor, and `intelgpu.c` hands it the
 * M700's. It writes only the AUX and GMBUS registers named here, and the
 * one clock-gating bit i915 sets around a GMBUS transfer.
 *
 * **Every offset, field and sequence is Linux's i915 and DRM, v6.12**:
 * `drivers/gpu/drm/i915/display/intel_dp_aux_regs.h` and `intel_dp_aux.c`
 * (the AUX registers, Skylake's control word, the header, the packing),
 * `intel_gmbus_regs.h`, `intel_gmbus.h` and `intel_gmbus.c` (GMBUS, its
 * pins on Skylake, an indexed read), `intel_hdmi.c` (which pin a port's
 * DDC is), `include/drm/display/drm_dp.h` and `drivers/gpu/drm/display/
 * drm_dp_helper.c` (the request and reply codes, how an I2C message
 * becomes AUX transactions), `drivers/gpu/drm/drm_edid.c` (the segment
 * and offset of a block, `drm_do_probe_ddc_edid`), and `i915_reg.h` for
 * the power wells, the DC states and the PCH's clock gating. The file and
 * the macro or function are named beside each below.
 */

#include <stdbool.h>
#include <stdint.h>

/*---- the AUX channel ----------------------------------------------------*/

/*
 * **Where** (`intel_dp_aux_regs.h`): `_DPA_AUX_CH_CTL` 0x64010 and
 * `_DPB_AUX_CH_CTL` 0x64110, so 0x100 a channel (`_MMIO_PORT`); five data
 * registers from `_DPA_AUX_CH_DATA1` 0x64014, four bytes each - twenty
 * bytes each way at most. Skylake uses these for channels A to D
 * (`skl_aux_ctl_reg`).
 */
#define IGPU_AUX_CH_CTL_A       0x64010u
#define IGPU_AUX_CH_DATA1_A     0x64014u
#define IGPU_AUX_CH_STRIDE      0x100u
#define IGPU_AUX_DATA_REGS      5u
#define IGPU_AUX_MSG_MAX        20u

/* `DP_AUX_CH_CTL`'s fields (`intel_dp_aux_regs.h`). */
#define IGPU_AUX_SEND_BUSY      (1u << 31)  /* DP_AUX_CH_CTL_SEND_BUSY: written to start, clear when done */
#define IGPU_AUX_DONE           (1u << 30)  /* DP_AUX_CH_CTL_DONE: write one to clear */
#define IGPU_AUX_INTERRUPT      (1u << 29)  /* DP_AUX_CH_CTL_INTERRUPT */
#define IGPU_AUX_TIME_OUT_ERROR (1u << 28)  /* DP_AUX_CH_CTL_TIME_OUT_ERROR: write one to clear */
#define IGPU_AUX_TIME_OUT_MAX   (3u << 26)  /* DP_AUX_CH_CTL_TIME_OUT_MAX: 1.6 ms on Skylake */
#define IGPU_AUX_RECEIVE_ERROR  (1u << 25)  /* DP_AUX_CH_CTL_RECEIVE_ERROR: write one to clear */
#define IGPU_AUX_SIZE_SHIFT     20u         /* DP_AUX_CH_CTL_MESSAGE_SIZE_MASK, 24:20 */
#define IGPU_AUX_SIZE_MASK      (0x1fu << 20)

/*
 * **The request codes** (`drm_dp.h`): I2C write 0, read 1, with "middle of
 * transaction" 4 to keep the I2C bus held between them; native DPCD write
 * 8, read 9. **The reply** is the first byte back, shifted down four
 * (`intel_dp_aux_transfer`): native ACK 0, NACK 1, DEFER 2 in bits 1:0,
 * and I2C ACK 0, NACK 1, DEFER 2 in bits 3:2.
 */
#define IGPU_AUX_I2C_WRITE      0x0u
#define IGPU_AUX_I2C_READ       0x1u
#define IGPU_AUX_I2C_MOT        0x4u
#define IGPU_AUX_NATIVE_WRITE   0x8u
#define IGPU_AUX_NATIVE_READ    0x9u
#define IGPU_AUX_PAYLOAD_MAX    16u         /* DP_AUX_MAX_PAYLOAD_BYTES */

enum igpu_aux_reply {
    IGPU_AUX_ACK = 0,           /* native and I2C both acknowledged */
    IGPU_AUX_NACK,              /* the sink refused (native) */
    IGPU_AUX_DEFER,             /* the sink is busy: ask again (native) */
    IGPU_AUX_I2C_NACK,          /* the I2C device behind it refused */
    IGPU_AUX_I2C_DEFER,         /* the I2C device is busy: ask again */
    IGPU_AUX_BAD,               /* a reply code DRM does not name */
};

/* Which AUX channel a DDI uses when the VBT does not say
 * (`default_aux_ch`): its own letter, but DDI E, which has no AUX on
 * Skylake, uses A's. */
unsigned igpu_aux_channel(unsigned port);
const char *igpu_aux_channel_name(unsigned channel);    /* "AUX A" ... */
uint32_t igpu_aux_ctl_at(unsigned channel);
uint32_t igpu_aux_data_at(unsigned channel, unsigned index);

/*
 * **What is written to `DP_AUX_CH_CTL` to send** (`skl_get_aux_send_ctl`,
 * less its interrupt-on-done bit, since the driver polls): busy, every
 * status bit written one to clear it, the longest timeout,
 * the message's size, and the sync pulses - 32 clocks
 * (`intel_dp_aux_sync_len`: 16 precharge and 16 preamble) and 18 for fast
 * wake (`intel_dp_aux_fw_sync_len`: 10 and 8), each written less one, in
 * 4:0 and 9:5. Skylake derives the AUX clock from the display clock and
 * needs no divider (`skl_get_aux_clock_divider`).
 */
uint32_t igpu_aux_send_ctl(unsigned send_bytes);

/* The bytes a reply holds, from the status read back (`MESSAGE_SIZE`). */
unsigned igpu_aux_status_bytes(uint32_t status);

/* Four bytes into a data register, the first in the top byte, and back
 * (`intel_dp_aux_pack`, `intel_dp_aux_unpack`). At most four are taken. */
uint32_t igpu_aux_pack(const uint8_t *src, unsigned bytes);
void igpu_aux_unpack(uint32_t v, uint8_t *dst, unsigned bytes);

/*
 * **A request, packed** (`intel_dp_aux_header`, `intel_dp_aux_transfer`):
 * the request code in the first byte's top half and the address's 19:16 in
 * its bottom, the address's 15:8 and 7:0, then the size less one - left
 * out altogether for a bare address with no data, which is what opens and
 * closes an I2C transaction. A write carries its data after; a read asks
 * for the size and one more byte, the reply code.
 *
 * Answers the bytes to send, into `tx` (20 bytes), and the bytes to expect
 * back in `*rx_bytes`; 0 for a size over sixteen, or a write without data.
 */
unsigned igpu_aux_request(uint8_t tx[IGPU_AUX_MSG_MAX], unsigned request, uint32_t address,
                          const uint8_t *data, unsigned size, unsigned *rx_bytes);

/* The reply byte, read (`drm_dp_i2c_do_msg` for I2C, which looks at the
 * native code first; `drm_dp_dpcd_access` looks only at the native). */
enum igpu_aux_reply igpu_aux_reply(uint8_t first, bool i2c);
const char *igpu_aux_reply_name(enum igpu_aux_reply r);

/*---- GMBUS --------------------------------------------------------------*/

/*
 * **Where** (`intel_gmbus_regs.h`): GMBUS0 to GMBUS5 at `mmio_base` plus
 * 0x5100, 0x5104, 0x5108, 0x510c, 0x5110 and 0x5120, and a PCH-split
 * machine's `mmio_base` is `PCH_DISPLAY_BASE`, 0xc0000 (`intel_gmbus.c`,
 * `intel_gmbus_setup`; `i915_reg.h`).
 */
#define IGPU_GMBUS0             0xc5100u    /* the pin and the rate */
#define IGPU_GMBUS1             0xc5104u    /* the command */
#define IGPU_GMBUS2             0xc5108u    /* the status */
#define IGPU_GMBUS3             0xc510cu    /* four data bytes, the first in the low byte */
#define IGPU_GMBUS4             0xc5110u    /* interrupt enables - not used here */
#define IGPU_GMBUS5             0xc5120u    /* a two-byte index - not used here */

#define IGPU_GMBUS_RATE_100KHZ  (0u << 8)   /* GMBUS0: what i915 takes "by default" */

#define IGPU_GMBUS_SW_CLR_INT   (1u << 31)  /* GMBUS1 */
#define IGPU_GMBUS_SW_RDY       (1u << 30)
#define IGPU_GMBUS_CYCLE_WAIT   (1u << 25)
#define IGPU_GMBUS_CYCLE_INDEX  (2u << 25)
#define IGPU_GMBUS_CYCLE_STOP   (4u << 25)
#define IGPU_GMBUS_COUNT_SHIFT  16u
#define IGPU_GMBUS_INDEX_SHIFT  8u
#define IGPU_GMBUS_ADDR_SHIFT   1u
#define IGPU_GMBUS_READ         1u
#define IGPU_GMBUS_COUNT_MAX    511u        /* GEN9_GMBUS_BYTE_COUNT_MAX */

#define IGPU_GMBUS_INUSE        (1u << 15)  /* GMBUS2 */
#define IGPU_GMBUS_HW_WAIT      (1u << 14)  /* GMBUS_HW_WAIT_PHASE */
#define IGPU_GMBUS_HW_RDY       (1u << 11)
#define IGPU_GMBUS_SATOER       (1u << 10)  /* no acknowledgement: nobody at the address */
#define IGPU_GMBUS_ACTIVE       (1u << 9)

/*
 * Display WA #0868 for a Sunrise Point PCH (`do_gmbus_xfer`,
 * `pch_gmbus_clock_gating`): the GMBUS unit's clock gating turned off for
 * a transfer and on again after, in `SOUTH_DSPCLK_GATE_D` 0xc2020's bit
 * 31 (`PCH_GMBUSUNIT_CLOCK_GATE_DISABLE`, `i915_reg.h`).
 */
#define IGPU_SOUTH_DSPCLK_GATE_D    0xc2020u
#define IGPU_PCH_GMBUS_GATE_DISABLE (1u << 31)

/*
 * **Which GMBUS pin a port's DDC is** (`intel_hdmi.c`,
 * `g4x_encoder_to_ddc_pin`, which Skylake on a Sunrise Point PCH takes;
 * `intel_gmbus.h`'s numbers, valid on Skylake by `gmbus_pins_skl`): DDI B
 * pin 5 (`GMBUS_PIN_DPB`), C 4 (`GMBUS_PIN_DPC`), D 6 (`GMBUS_PIN_DPD`).
 * 0 for A and E, which have no HDMI DDC on this engine.
 */
unsigned igpu_gmbus_pin(unsigned port);

/* GMBUS0: the pin at 100 kHz (`intel_gmbus_setup`'s `reg0`). */
uint32_t igpu_gmbus0(unsigned pin);

/*
 * **GMBUS1 for a read** (`gmbus_xfer_read_chunk`; with an index,
 * `gmbus_index_xfer`): the index cycle and the one-byte index when the
 * read follows a one-byte write to the same address - the EDID's offset -
 * then a wait cycle, the count, the 7-bit address shifted up one, read,
 * and software ready. **For a write** (`gmbus_xfer_write_chunk`): the
 * same without the index, written; its first four bytes go to GMBUS3
 * before it.
 */
uint32_t igpu_gmbus1_read(unsigned addr, unsigned count, bool indexed, unsigned index);
uint32_t igpu_gmbus1_write(unsigned addr, unsigned count);

/* GMBUS3, unpacked: the first byte in the low byte (`gmbus_xfer_read_chunk`). */
void igpu_gmbus_unpack(uint32_t v, uint8_t *dst, unsigned bytes);
uint32_t igpu_gmbus_pack(const uint8_t *src, unsigned bytes);

/*---- the EDID's blocks --------------------------------------------------*/

#define IGPU_EDID_ADDR          0x50u       /* DDC_ADDR (`drm_edid.c`) */
#define IGPU_EDID_SEGMENT_ADDR  0x30u       /* DDC_SEGMENT_ADDR */
#define IGPU_EDID_BLOCKS_MAX    4u          /* what is kept: the base block and three */

/* Where block `n` is (`drm_do_probe_ddc_edid`): segment n / 2, which is
 * written to 30h only when it is not 0 - "to not upset non-compliant DDC
 * monitors" - and offset n * 128 within it, a byte. */
void igpu_edid_place(unsigned block, unsigned *segment, unsigned *offset);

/* How many blocks to read, from the base block's extension count (its
 * byte 126): that and one, at most IGPU_EDID_BLOCKS_MAX. */
unsigned igpu_edid_blocks(unsigned extensions);

/*---- the reads, end to end ------------------------------------------------*/

/*
 * **The sequences** - one EDID block as `drm_do_probe_ddc_edid` asks for
 * it, turned into AUX transactions as `drm_dp_i2c_xfer` turns it and into
 * GMBUS cycles as `do_gmbus_xfer` does - over four functions the caller
 * supplies, so the driver gives them its registers and its clock and the
 * host test gives them a simulated monitor.
 *
 * **Nothing here waits without a bound** (`CLAUDE.md`, *Nothing waits on
 * hardware*): every poll is i915's own limit - 10 ms for an AUX
 * transaction, 50 ms for a GMBUS byte, 10 ms for GMBUS to go idle - and
 * all of them together are held to IGPU_EDID_BUDGET_US from the first
 * register touched. Past it the read gives up, leaves the channel as i915
 * leaves it after a failure, and says why.
 */
struct igpu_io {
    void     *ctx;
    uint32_t (*read)(void *ctx, uint32_t offset);
    void     (*write)(void *ctx, uint32_t offset, uint32_t value);
    uint64_t (*now_us)(void *ctx);
    void     (*wait_us)(void *ctx, unsigned us);
};

#define IGPU_EDID_BUDGET_US     300000u     /* the whole read, every block and retry */
#define IGPU_DPCD_CAPS          16u         /* DP_DPCD_REV 0x000 onwards: the receiver's capabilities */

struct igpu_edid {
    uint8_t     bytes[IGPU_EDID_BLOCKS_MAX * 128u];
    unsigned    blocks;             /* read whole; 0 when nothing was */
    bool        aux;                /* over AUX (DisplayPort), or GMBUS (HDMI, DVI) */
    unsigned    channel;            /* the AUX channel, 0 is A */
    unsigned    pin;                /* the GMBUS pin */
    const char *why;                /* why the read stopped; NULL when it did not */
    unsigned    failed_block;
    uint32_t    last_status;        /* DP_AUX_CH_CTL or GMBUS2, as last read */
    unsigned    transactions;       /* AUX transactions sent, or GMBUS cycles */
    unsigned    defers, retries;
    unsigned    elapsed_us;
    bool        dpcd_ok;            /* DisplayPort only */
    uint8_t     dpcd[IGPU_DPCD_CAPS];
};

/* The EDID over an AUX channel, and the sink's first sixteen DPCD bytes
 * beside it. True when the base block arrived. */
bool igpu_edid_over_aux(const struct igpu_io *io, unsigned channel, struct igpu_edid *out);

/* The EDID over a GMBUS pin. True when the base block arrived. */
bool igpu_edid_over_gmbus(const struct igpu_io *io, unsigned pin, struct igpu_edid *out);

/*---- whether the channel has power ---------------------------------------*/

/*
 * **The power wells** (`i915_reg.h`, `intel_display_power_map.c`): AUX B,
 * C and D are in power well 2 on Skylake (`SKL_PW_2_POWER_DOMAINS`), AUX A
 * in the "DC off" domain - on while no DC state is allowed. A well's state
 * is bit `idx * 2` of `HSW_PWR_WELL_CTL1` (the BIOS's requests, 0x45400)
 * and `HSW_PWR_WELL_CTL2` (the driver's, 0x45404) alike
 * (`HSW_PWR_WELL_CTL_STATE`); power well 2 is index 15
 * (`SKL_PW_CTL_IDX_PW_2`). `DC_STATE_EN` 0x45504's 1:0 allow DC5 or DC6,
 * in which the DMC may turn the AUX's power off between transactions.
 * Both are read, never written: if the channel has no power, D3 says so
 * and does not ask.
 */
#define IGPU_PWR_WELL_CTL1      0x45400u
#define IGPU_PWR_WELL_CTL2      0x45404u
#define IGPU_PW2_STATE          (1u << 30)  /* HSW_PWR_WELL_CTL_STATE(15) */
#define IGPU_DC_STATE_EN        0x45504u
#define IGPU_DC_STATE_DC5_DC6   0x3u        /* DC_STATE_EN_UPTO_DC5_DC6_MASK */

/* Why an AUX channel cannot be asked now, or NULL when it can. */
const char *igpu_aux_unpowered(unsigned channel, uint32_t pwr_ctl1, uint32_t pwr_ctl2,
                               uint32_t dc_state);

#endif
