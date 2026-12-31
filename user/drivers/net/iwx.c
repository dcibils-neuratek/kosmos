/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **Intel's Wi-Fi 6 radios, driven from a process** (`docs/wifi.md` W8):
 * the ThinkPad T14's AX201 first, on OpenBSD's `iwx(4)` model.
 *
 *   the radio  <--- registers, three rings, the context info ---  this
 *
 * **W8b: as far as the chip saying it is alive.** The 22000 family loads
 * its own firmware: the driver copies every section of the file into
 * memory the chip can reach, writes one page - the *context info* - saying
 * where each is and where the receive ring and the command queue are, and
 * tells the chip to start. The chip then reads it all, runs it, and puts an
 * ALIVE notification on the receive ring. That notification, read and
 * logged, is the proof this step asks for, on the T14 through `log iwx`.
 *
 * **W8c: a controller.** After alive the driver sends `iwx_init_hw`'s
 * commands one at a time on the command queue - `iwx_ctl.c` decides which
 * and reads the answers - and logs the bands, channels, antennas, country
 * and MAC address the radio reports.
 *
 * **W8d: a scan.** Once ready the driver asks for a passive scan of every
 * channel the NVM allows (`iwx_scan.c`). The chip hands back each frame it
 * hears as an RX_MPDU packet on the receive ring; each beacon is read with
 * `ieee80211_parse_beacon` and each network logged once, then the count
 * when the scan completes.
 *
 * **W8e: the station's door.** Under `opt/kosmos/wifi=intel` init hands
 * this process the door `wifid` attaches through, as the USB driver is
 * handed it for a Realtek dongle (`wifiring.h`). The ring's words say the
 * radio is ready with its address once the first scan is over. A tune
 * becomes a one-channel firmware scan whose frames go up the ring; the
 * station's probe requests are dropped, since the firmware sends its own.
 *
 * **W8f1: the firmware told the network.** The station's authentication
 * frame names the BSSID. The driver finds the network's beacon among those
 * heard and sends `iwx_join.c`'s commands: PHY context, RLC, MAC context,
 * binding, station, the management queue and session. A leave drains
 * and flushes the station, then sends the removals.
 *
 * **W8f2: frames out.** Once the firmware knows the network, the
 * station's frames go on the management queue as `iwx_tx` puts them
 * there (`iwx_tx.c`), the authentication frame first. The answers come up
 * the ring as frames heard. Associating and keys are refused until W8f2b
 * and W8f3.
 *
 * **W8g: `opt/kosmos/iwx=simulated`.** Where there is no Intel radio, the
 * boot word puts `iwxsim.c` in the chip's place: the same commands, built
 * and answered the same way, with no registers, so the gate walks W8c to
 * W8f2 on QEMU against `wifisim`'s networks. A frame's TFD holds this
 * process's addresses there, and `iwxsim` reads the frame through them.
 *
 * Every register write and its order is `iwx`'s - `iwx_start_hw`,
 * `iwx_start_fw`, `iwx_ctxt_info_init` and `iwx_intr` in `if_iwx.c` at
 * master on 2 December 2026 - named beside each, since Intel publishes no
 * datasheet and those functions are the description there is. What is in
 * bytes rather than registers - the device table, the firmware file, the
 * context info, a receive buffer's packets - is `iwx_decode.c`, held on the
 * Mac by `tools/test_iwx.c` against the real file.
 *
 * **Once the firmware runs, this process does not exit.** The chip writes
 * into the pages it was handed whenever it has something to say, and pages
 * a process gave back are somebody else's; so from the moment the CPU is
 * started the process keeps its memory and answers the chip's interrupts.
 * Before that moment it may stop at any point and does, with a line saying
 * where.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "kosmos.h"
#include "mmio.h"
#include "init/say.h"
#include "bytes.h"
#include "../firmware.h"
#include "iwx_decode.h"
#include "iwx_ba.h"
#include "iwx_ctl.h"
#include "iwx_scan.h"
#include "iwx_tx.h"
#include "iwxsim.h"
#include "servers/wifi/ieee80211.h"
#include "ended.h"
#include "ethproto.h"
#include "ethring.h"
#include "wifiring.h"

/*------------------------------------------------------------------ registers
 *
 * `if_iwxreg.h`, by its names without the IWX_ prefix. Only what this step
 * writes or reads.
 */
#define CSR_HW_IF_CONFIG_REG        0x000u
#define CSR_INT_COALESCING          0x004u      /* one byte */
#define CSR_INT_PERIODIC            0x005u      /* one byte: 0 off, 255 is 8 ms */
#define CSR_INT                     0x008u
#define CSR_INT_MASK                0x00Cu
#define CSR_FH_INT_STATUS           0x010u
#define CSR_RESET                   0x020u
#define CSR_GP_CNTRL                0x024u
#define CSR_HW_REV                  0x028u
#define CSR_GIO_REG                 0x03Cu
#define CSR_CTXT_INFO_BA            0x040u
#define CSR_UCODE_DRV_GP1_CLR       0x05Cu
#define CSR_MBOX_SET_REG            0x088u
#define CSR_HW_RF_ID                0x09Cu
#define CSR_MAC_SHADOW_REG_CTRL     0x0A8u
#define CSR_GIO_CHICKEN_BITS        0x100u
#define CSR_DBG_HPET_MEM_REG        0x240u
#define CSR_DBG_LINK_PWR_MGMT_REG   0x250u
#define HBUS_TARG_PRPH_WADDR        0x444u
#define HBUS_TARG_PRPH_RADDR        0x448u
#define HBUS_TARG_PRPH_WDAT         0x44Cu
#define HBUS_TARG_PRPH_RDAT         0x450u
#define HBUS_TARG_WRPTR             0x460u
#define CSR_MAC_ADDR_STRAP          0x388u      /* the 22000 family's base 0x380, + 8 */
#define CSR_MAC_ADDR_OTP            0x380u
#define RFH_Q0_FRBDCB_WIDX_TRG      0x1C80u

#define HW_IF_CONFIG_MAC_DASH       0x00000003u
#define HW_IF_CONFIG_MAC_STEP       0x0000000Cu
#define HW_IF_CONFIG_MAC_SI         0x00000100u
#define HW_IF_CONFIG_RADIO_SI       0x00000200u
#define HW_IF_CONFIG_PHY_TYPE       0x00000C00u
#define HW_IF_CONFIG_PHY_DASH       0x00003000u
#define HW_IF_CONFIG_PHY_STEP       0x0000C000u
#define HW_IF_CONFIG_HAP_WAKE_L1A   0x00080000u
#define HW_IF_CONFIG_NIC_READY      0x00400000u
#define HW_IF_CONFIG_PREPARE        0x08000000u

#define INT_ALIVE                   (1u << 0)
#define INT_SW_RX                   (1u << 3)
#define INT_WAKEUP                  (1u << 1)
#define INT_RF_KILL                 (1u << 7)
#define INT_SW_ERR                  (1u << 25)
#define INT_FH_TX                   (1u << 27)
#define INT_RX_PERIODIC             (1u << 28)
#define INT_HW_ERR                  (1u << 29)
#define INT_FH_RX                   (1u << 31)
/* `IWX_CSR_INI_SET_MASK`: what the running firmware may interrupt for. */
#define INT_RUNNING (INT_ALIVE | INT_WAKEUP | INT_SW_RX | INT_RF_KILL | INT_SW_ERR | \
                     INT_FH_TX | INT_RX_PERIODIC | INT_HW_ERR | INT_FH_RX)
#define FH_INT_RX_MASK              ((1u << 30) | (1u << 17) | (1u << 16))
#define FH_INT_TX_MASK              ((1u << 1) | (1u << 0))

#define RESET_SW_RESET              0x00000080u
#define RESET_LINK_PWR_MGMT_DISABLED 0x80000000u

#define GP_CNTRL_MAC_CLOCK_READY    0x00000001u
#define GP_CNTRL_INIT_DONE          0x00000004u
#define GP_CNTRL_MAC_ACCESS_REQ     0x00000008u
#define GP_CNTRL_GOING_TO_SLEEP     0x00000010u
#define GP_CNTRL_RFKILL_WAKE_L1A_EN 0x04000000u
#define GP_CNTRL_HW_RF_KILL_SW      0x08000000u

#define GIO_L0S_DISABLED            0x00000002u
#define GIO_CHICKEN_L1A_NO_L0S_RX   0x00800000u
#define DBG_HPET_MEM_VAL            0xFFFF0000u
#define MBOX_OS_ALIVE               0x20u
#define UCODE_SW_BIT_RFKILL         0x00000002u
#define UCODE_BIT_CMD_BLOCKED       0x00000004u
#define HOST_INT_TIMEOUT_DEF        0x40u

/* Peripheral registers, reached through HBUS_TARG_PRPH_*. */
#define PRPH_MASK                   0x000FFFFFu     /* the 22000 family's */
#define HPM_DEBUG                   0xA03440u
#define PERSISTENCE_BIT             (1u << 12)
#define PREG_PRPH_WPROT_22000       0xA04D00u
#define PREG_WFPM_ACCESS            (1u << 12)
#define HPM_HIPM_GEN_CFG            0xA03458u
#define HIPM_CR_PG_EN               (1u << 0)
#define HIPM_CR_SLP_EN              (1u << 1)
#define HIPM_CR_FORCE_ACTIVE        (1u << 10)
#define HPM_UMAC_LTR                0xA03480u
#define HPM_MAC_LTR_CSR             0xA0348Cu
#define HPM_MAC_LTR_ENABLE_ALL      0xFu
#define UREG_CHICK                  0xA05C00u
#define UREG_CHICK_MSI_ENABLE       (1u << 24)
#define UREG_CPU_INIT_RUN           0xA05C44u

/* `iwx_set_ltr`'s value: 250 microseconds, snooped and not. */
#define LTR_250_US                  0x88FA80FAu

/* IWX_FW_PHY_CFG_RADIO_*: the PHY_SKU TLV's radio type, step and dash. */
#define PHY_RADIO_TYPE(v)           ((v) & 0x3u)
#define PHY_RADIO_STEP(v)           (((v) >> 2) & 0x3u)
#define PHY_RADIO_DASH(v)           (((v) >> 4) & 0x3u)

/*---------------------------------------------------------------- memory
 *
 * Three regions, each one physical run: the rings - the context info, the
 * receive ring's three parts, the command queue, a 512-byte slot for each
 * command's bytes and a page for a command too long for its slot, which is
 * safe because one command is in flight at a time - in one; the 512
 * receive buffers in a second; and the firmware's sections, each at the
 * start of a page as `iwx_dma_contig_alloc` gives them, in a third.
 */
#define PAGE                4096u
#define AT_CONTEXT          (0u * PAGE)
#define AT_RX_FREE          (1u * PAGE)     /* 512 eight-byte descriptors */
#define AT_RX_USED          (2u * PAGE)     /* 512 four-byte ones */
#define AT_RX_STATUS        (3u * PAGE)     /* struct iwx_rb_status */
#define AT_CMD_QUEUE        (4u * PAGE)     /* 256 TFDs of 256 bytes */
#define TFD_BYTES           256u
#define AT_CMD_BYTES        (AT_CMD_QUEUE + IWX_TX_QUEUE_SIZE * TFD_BYTES)
#define CMD_SLOT            512u
#define AT_CMD_LONG         (AT_CMD_BYTES + IWX_TX_QUEUE_SIZE * CMD_SLOT)
#define RINGS_PAGES         (AT_CMD_LONG / PAGE + 1u)

#define RX_BUFFERS          IWX_RX_QUEUE_SIZE
#define ALIVE_WAIT_MS       1000u           /* `iwx_load_firmware`'s second */
#define LOOK_MS             10u             /* how often the registers are read */
#define REST_LOOK_MS        250u            /* how often, with no firmware running */
#define REST_MIN_MS         1000u           /* before a firmware that stopped is started again */
#define REST_MAX_MS         60000u          /* ...doubled up to this while it keeps stopping */
#define STEADY_S            60u             /* a life this long starts the doubling over */
#define SIM_STOP_STEPS      600u
#define HALT_AFTER_MS       30000u          /* joined this long before a halt asked for */
#define UREG_NIC_SET_NMI_DRIVER  0x00a05c10u    /* 9000 family and later */
#define NMI_FROM_DRIVER          (1u << 24)
#define IWX_MAC_CONF_GROUP       0x03u          /* `iwx_join.h`'s */
#define IWX_CHANNEL_SWITCH_START 0xffu
#define ANSWER_WAIT_MS      1000u           /* `iwx_send_cmd`'s second */
#define SCAN_WAIT_MS        15000u          /* IWX_SCHED_SCAN_WATCHDOG */

/*
 * The management queue, in a region of its own: 256 TFDs, the byte
 * counts, and a 64-byte head and a 2 KB body for each slot. Under
 * `iwxsim` a TFD holds this process's own addresses, which the simulator
 * reads as the chip reads bus addresses.
 */
#define AT_TX_TFDS          (0u * PAGE)
#define AT_TX_COUNTS        (16u * PAGE)
#define AT_TX_HEADS         (17u * PAGE)
#define AT_TX_BODIES        (21u * PAGE)
#define TX_PAGES            (21u + IWX_TX_SLOTS * IWX_TX_BODY_MAX / PAGE)

/* 802.11n's capabilities (802.11 9.4.2.55). */
#define HT_NO_SAVING        (3u << 2)   /* every antenna listens all the time */
#define HT_SHORT_GUARD_20   (1u << 5)
#define HT_RX_STBC          (1u << 8)   /* of one stream */
#define HT_BUNDLE_64K       3u
#define HT_GAP_4US          (5u << 2)

struct region {
    uintptr_t mem;
    uint64_t  bus;
};

static long console = -1;

static struct {
    uintptr_t regs;
    uint64_t  hz;                   /* the counter's */
    uint64_t  tick_hz;              /* the scheduler's */
    struct iwx_device device;
    uint32_t  hw_rev;               /* as `iwx_attach` keeps it */
    uint32_t  hw_rev_raw;
    uint32_t  rf_id;
    uint32_t  intmask;
    long      irq;
    struct region rings, rx, fw, tx;
    unsigned  rx_cur;
    bool      alive;
    bool      moved;                /* the network joined is changing channel */
    struct iwx_alive alive_says;
    struct iwx_ctl ctl;
    unsigned  cmd_cur;              /* the command queue's write index */
    unsigned  tx_cur, tx_tail;      /* the management queue's next slot, and the first not done */
    uint64_t  sent_at;              /* the counter when the last one went */
    uint8_t   mac[6];
    uint16_t  pci_id;
    struct iwx_heard heard;
} radio;

/* The station's side: its door, its ring, and what it asked for. */
static struct {
    long      door;                 /* `wifid` attaches through it */
    long      pulse;                /* /Devices/wifi, told when to look */
    struct wifi_ring *ring;
    long      ring_cap;
    uint32_t  pid;
    bool      announced;            /* READY published to this ring */
    bool      called;               /* the station told to attach */
    bool      orphan;               /* the station that gave the ring has ended */
    uint64_t  looked_at;            /* the counter when that was last asked */
    bool      more;                 /* frames up since the last pulse */
    uint8_t   pending;              /* a channel asked for, not yet scanned */
    bool      join_pending;         /* an authentication frame named a network */
    uint8_t   join_bssid[6];
    uint8_t   held[WIFI_RING_SLOT];  /* that frame, sent once the firmware knows the network */
    uint32_t  held_length;
    bool      leave_pending;
    uint16_t  aid;                  /* the association's id, heard and not yet told */
    bool      keying;               /* a key is with the firmware */
    bool      key_pairwise;         /* ...which one, and a group key's receive counter */
    uint8_t   key_index;
    uint64_t  key_rsc;
    struct iwx_rx_keys keys;        /* the receive counters of the keys installed */
    uint8_t   opened[WIFI_RING_SLOT];   /* a heard frame, as it goes up */
} station = { .door = -1, .pulse = -1, .ring_cap = -1 };

static struct iwx_firmware firmware;
static uint8_t context[IWX_CONTEXT_INFO_BYTES];
static struct iwx_context_addrs addrs;
static struct iwx_ctl_facts facts;
static bool simulated;
static bool stops;                  /* the simulated firmware stops, once */
static bool halts;                  /* a real chip's firmware is stopped, once */
static bool knew_network;           /* the firmware has been told of one since it started */
static struct iwxsim sim;
static uint8_t sim_cmd[IWX_CMD_HEADER + IWX_CMD_PAYLOAD_MAX];
static struct iwx_cmd cmd;
static uint8_t sim_rx[IWXSIM_RX_BYTES];

/*------------------------------------------------------------- the bus */

static uint32_t rd(unsigned at)
{
    return mmio_read32(radio.regs + at);
}

static void wr(unsigned at, uint32_t value)
{
    mmio_write32(radio.regs + at, value);
}

static void set_bits(unsigned at, uint32_t bits)
{
    wr(at, rd(at) | bits);
}

static void clear_bits(unsigned at, uint32_t bits)
{
    wr(at, rd(at) & ~bits);
}

/* At least `us` microseconds, on the counter: `DELAY`. */
static void delay_us(unsigned us)
{
    uint64_t until = kosmos_ticks() + radio.hz * us / 1000000u + 1u;

    while (kosmos_ticks() < until) {
    }
}

/* `iwx_poll_bit`: true once `(reg & mask) == (bits & mask)`, within `us`. */
static bool poll_bit(unsigned at, uint32_t bits, uint32_t mask, unsigned us)
{
    uint64_t until = kosmos_ticks() + radio.hz * us / 1000000u + 1u;

    for (;;) {
        if ((rd(at) & mask) == (bits & mask)) {
            return true;
        }
        if (kosmos_ticks() >= until) {
            return false;
        }
    }
}

/* `iwx_read_prph_unlocked` and `iwx_write_prph_unlocked`: through the
 * HBUS window, the address masked and three in its top byte. The barrier
 * between the address and the data is inside `mmio_write32`. */
static uint32_t prph_read(uint32_t addr)
{
    wr(HBUS_TARG_PRPH_RADDR, (addr & PRPH_MASK) | (3u << 24));
    return rd(HBUS_TARG_PRPH_RDAT);
}

static void prph_write(uint32_t addr, uint32_t value)
{
    wr(HBUS_TARG_PRPH_WADDR, (addr & PRPH_MASK) | (3u << 24));
    wr(HBUS_TARG_PRPH_WDAT, value);
}

/*
 * `iwx_nic_lock`: ask the MAC to stay awake for the host, and wait until
 * its clock is up and it is not on its way to sleep. Held only across a
 * few writes here, never nested, so there is no count.
 */
static bool nic_lock(void)
{
    set_bits(CSR_GP_CNTRL, GP_CNTRL_MAC_ACCESS_REQ);
    delay_us(2);
    return poll_bit(CSR_GP_CNTRL, GP_CNTRL_MAC_CLOCK_READY,
                    GP_CNTRL_MAC_CLOCK_READY | GP_CNTRL_GOING_TO_SLEEP, 150000);
}

static void nic_unlock(void)
{
    clear_bits(CSR_GP_CNTRL, GP_CNTRL_MAC_ACCESS_REQ);
}

/* `iwx_set_bits_mask_prph`, under the lock. */
static bool prph_change(uint32_t addr, uint32_t set, uint32_t keep)
{
    if (!nic_lock()) {
        return false;
    }
    prph_write(addr, (prph_read(addr) & keep) | set);
    nic_unlock();
    return true;
}

/*------------------------------------------------------------ the log */

static void say_reg(struct say_line *line, const char *name, uint32_t value)
{
    say_text(line, name);
    say_hex(line, value, 8);
}

/* Where it stopped, and the four registers that say how far the chip got. */
static void say_stop(const char *what)
{
    struct say_line line;

    say_begin(&line);
    say_text(&line, "iwx: ");
    say_text(&line, what);
    if (simulated) {
        say_send(console, &line);
        return;
    }
    say_reg(&line, " (GP_CNTRL ", rd(CSR_GP_CNTRL));
    say_reg(&line, " HW_IF_CONFIG ", rd(CSR_HW_IF_CONFIG_REG));
    say_reg(&line, " INT ", rd(CSR_INT));
    say_reg(&line, " RESET ", rd(CSR_RESET));
    say_text(&line, ")");
    say_send(console, &line);
}

static void say_pci(const struct dev_info *dev)
{
    struct say_line line;

    say_begin(&line);
    say_text(&line, "iwx: ");
    say_text(&line, radio.device.model);
    say_text(&line, " (8086:");
    say_hex(&line, dev->line, 4);
    say_text(&line, ") at ");
    say_hex(&line, dev->where >> 8, 2);
    say_text(&line, ":");
    say_hex(&line, (dev->where >> 3) & 0x1Fu, 2);
    say_text(&line, ".");
    say_dec(&line, dev->where & 0x7u);
    say_text(&line, ", revision ");
    say_hex(&line, radio.hw_rev, 4);
    say_text(&line, ", RF ");
    say_hex(&line, radio.rf_id, 8);
    say_text(&line, radio.device.integrated ? ", in the chipset" : ", on a card");
    say_send(console, &line);
}

/*---------------------------------------------------------- start_hw */

/* `iwx_set_hw_ready` */
static bool hw_ready(void)
{
    set_bits(CSR_HW_IF_CONFIG_REG, HW_IF_CONFIG_NIC_READY);

    if (!poll_bit(CSR_HW_IF_CONFIG_REG, HW_IF_CONFIG_NIC_READY,
                  HW_IF_CONFIG_NIC_READY, 50)) {
        return false;
    }
    set_bits(CSR_MBOX_SET_REG, MBOX_OS_ALIVE);
    return true;
}

/* `iwx_prepare_card_hw`: ready, or woken and asked again for 1.5 s. */
static bool prepare_card(void)
{
    unsigned tries, waited;

    if (hw_ready()) {
        return true;
    }

    set_bits(CSR_DBG_LINK_PWR_MGMT_REG, RESET_LINK_PWR_MGMT_DISABLED);
    delay_us(1000);

    for (tries = 0, waited = 0; tries < 10u; tries++) {
        set_bits(CSR_HW_IF_CONFIG_REG, HW_IF_CONFIG_PREPARE);

        do {
            if (hw_ready()) {
                return true;
            }
            delay_us(200);
            waited += 200;
        } while (waited < 150000u);

        delay_us(25000);
    }
    return false;
}

/* `iwx_clear_persistence_bit`: the 22000s keep some state across a
 * reset unless this is cleared, which a write-protected chip refuses. */
static bool clear_persistence(void)
{
    uint32_t hpm = prph_read(HPM_DEBUG);

    if (hpm != 0xA5A5A5A0u && (hpm & PERSISTENCE_BIT) != 0) {
        if ((prph_read(PREG_PRPH_WPROT_22000) & PREG_WFPM_ACCESS) != 0) {
            return false;
        }
        prph_write(HPM_DEBUG, hpm & ~PERSISTENCE_BIT);
    }
    return true;
}

/* `iwx_sw_reset`, for the families before BZ. */
static void sw_reset(void)
{
    set_bits(CSR_RESET, RESET_SW_RESET);
    delay_us(5000);
}

/* `iwx_apm_init` with `iwx_apm_config`: L0s off, the clock up. */
static bool apm_init(void)
{
    set_bits(CSR_GIO_CHICKEN_BITS, GIO_CHICKEN_L1A_NO_L0S_RX);
    set_bits(CSR_DBG_HPET_MEM_REG, DBG_HPET_MEM_VAL);
    set_bits(CSR_HW_IF_CONFIG_REG, HW_IF_CONFIG_HAP_WAKE_L1A);
    set_bits(CSR_GIO_REG, GIO_L0S_DISABLED);
    set_bits(CSR_GP_CNTRL, GP_CNTRL_INIT_DONE);

    return poll_bit(CSR_GP_CNTRL, GP_CNTRL_MAC_CLOCK_READY,
                    GP_CNTRL_MAC_CLOCK_READY, 25000);
}

/* `iwx_start_hw` */
static bool start_hw(void)
{
    if (!prepare_card()) {
        say_stop("the chip never said it was ready");
        return false;
    }

    if (!clear_persistence()) {
        say_stop("its persistence bit is write-protected");
        return false;
    }

    sw_reset();

    if (radio.device.integrated) {
        /* `iwx_force_power_gating`, between two resets. */
        set_bits(CSR_GP_CNTRL, GP_CNTRL_INIT_DONE);
        delay_us(20);

        if (!poll_bit(CSR_GP_CNTRL, GP_CNTRL_MAC_CLOCK_READY,
                      GP_CNTRL_MAC_CLOCK_READY, 25000)) {
            say_stop("its clock did not settle before power gating");
            return false;
        }

        if (!prph_change(HPM_HIPM_GEN_CFG, HIPM_CR_FORCE_ACTIVE, ~0u)) {
            say_stop("the MAC would not wake for power gating");
            return false;
        }
        delay_us(20);
        (void)prph_change(HPM_HIPM_GEN_CFG, HIPM_CR_PG_EN | HIPM_CR_SLP_EN, ~0u);
        delay_us(20);
        (void)prph_change(HPM_HIPM_GEN_CFG, 0, ~HIPM_CR_FORCE_ACTIVE);

        sw_reset();
    }

    (void)kosmos_dev_reach(DEV_INTEL_WIFI, 0);

    if (!apm_init()) {
        say_stop("its clock did not settle");
        return false;
    }

    /* `iwx_conf_msix_hw` without MSI-X: tell the chip it raises MSI. */
    if (nic_lock()) {
        prph_write(UREG_CHICK, UREG_CHICK_MSI_ENABLE);
        nic_unlock();
    }

    /* `iwx_enable_rfkill_int` */
    radio.intmask = INT_RF_KILL;
    wr(CSR_INT_MASK, radio.intmask);
    set_bits(CSR_GP_CNTRL, GP_CNTRL_RFKILL_WAKE_L1A_EN);
    return true;
}

/*---------------------------------------------------------- memory */

static bool region_make(unsigned pages, struct region *out)
{
    long region = kosmos_mem_create_flags(pages, MEM_CONTIGUOUS);
    long mapped = region < 0 ? region : kosmos_mem_map(region);
    long bus = mapped < 0 ? mapped : kosmos_mem_phys(region);

    if (region < 0 || mapped < 0 || bus <= 0) {
        return false;
    }
    out->mem = (uintptr_t)mapped;
    out->bus = (uint64_t)bus;
    return true;
}

static unsigned pages_of(uint32_t bytes)
{
    return (bytes + PAGE - 1u) / PAGE;
}

/* `iwx_update_rx_desc`: a buffer's address, its index in the low 12 bits. */
static void rx_desc_fill(void)
{
    unsigned i;

    for (i = 0; i < RX_BUFFERS; i++) {
        put_le64((uint8_t *)(radio.rings.mem + AT_RX_FREE) + i * 8u,
                 (radio.rx.bus + (uint64_t)i * PAGE) | (i & 0xFFFu));
    }
}

/* The memory the chip reads and writes, made once. */
static bool memory_make(void)
{
    const struct iwx_firmware *f = &firmware;
    unsigned i, pages = 0;

    if (!region_make(RINGS_PAGES, &radio.rings) ||
        !region_make(RX_BUFFERS, &radio.rx)) {
        return false;
    }

    for (i = 0; i < f->lmac; i++) {
        pages += pages_of(f->sections[i].length);
    }
    for (i = 0; i < f->umac; i++) {
        pages += pages_of(f->sections[f->umac_at + i].length);
    }
    for (i = 0; i < f->paging; i++) {
        pages += pages_of(f->sections[f->paging_at + i].length);
    }

    return region_make(pages, &radio.fw);
}

/*
 * Every section of the runtime image copied to the start of a page of its
 * own (`iwx_init_fw_sec`) - the LMAC's, the UMAC's and the paging, without
 * the two separators between them - and the rings and the context info as a
 * firmware expects to find them. Done before each start, since the last
 * firmware wrote over them.
 */
static bool memory_fill(void)
{
    const struct iwx_firmware *f = &firmware;
    unsigned i, part, at = 0;

    memset((void *)radio.rings.mem, 0, RINGS_PAGES * PAGE);
    memset(&addrs, 0, sizeof(addrs));

    for (part = 0; part < 3u; part++) {
        unsigned first = part == 0 ? 0 : part == 1 ? f->umac_at : f->paging_at;
        unsigned count = part == 0 ? f->lmac : part == 1 ? f->umac : f->paging;
        uint64_t *to = part == 0 ? addrs.lmac : part == 1 ? addrs.umac : addrs.paging;

        for (i = 0; i < count; i++) {
            const struct iwx_section *s = &f->sections[first + i];

            memcpy((void *)(radio.fw.mem + at), s->data, s->length);
            to[i] = radio.fw.bus + at;
            at += pages_of(s->length) * PAGE;
        }
    }

    addrs.lmac_count   = f->lmac;
    addrs.umac_count   = f->umac;
    addrs.paging_count = f->paging;
    addrs.mac_id       = (uint16_t)radio.hw_rev_raw;
    addrs.rx_free      = radio.rings.bus + AT_RX_FREE;
    addrs.rx_used      = radio.rings.bus + AT_RX_USED;
    addrs.rx_status    = radio.rings.bus + AT_RX_STATUS;
    addrs.cmd_queue    = radio.rings.bus + AT_CMD_QUEUE;

    if (iwx_context_info(&addrs, context) != IWX_OK) {
        return false;
    }
    memcpy((void *)(radio.rings.mem + AT_CONTEXT), context, sizeof(context));
    rx_desc_fill();
    return true;
}

/*---------------------------------------------------------- start_fw */

/* `iwx_nic_config`: the MAC's step and dash, and the radio the file names. */
static void nic_config(void)
{
    uint32_t phy = firmware.phy_sku;
    uint32_t mask = HW_IF_CONFIG_MAC_DASH | HW_IF_CONFIG_MAC_STEP |
                    HW_IF_CONFIG_PHY_STEP | HW_IF_CONFIG_PHY_DASH |
                    HW_IF_CONFIG_PHY_TYPE | HW_IF_CONFIG_RADIO_SI |
                    HW_IF_CONFIG_MAC_SI;
    uint32_t value = ((radio.hw_rev >> 2) & 0x3u) << 2 |   /* MAC step */
                     (radio.hw_rev & 0x3u) |               /* MAC dash */
                     PHY_RADIO_TYPE(phy) << 10 |
                     PHY_RADIO_STEP(phy) << 14 |
                     PHY_RADIO_DASH(phy) << 12;

    wr(CSR_HW_IF_CONFIG_REG, (rd(CSR_HW_IF_CONFIG_REG) & ~mask) | value);
}

/* `iwx_start_fw` up to `iwx_ctxt_info_init`'s kick. */
static bool start_fw(void)
{
    wr(CSR_INT, ~0u);
    wr(CSR_INT_MASK, 0);                            /* `iwx_disable_interrupts` */
    wr(CSR_INT, ~0u);
    wr(CSR_FH_INT_STATUS, ~0u);

    wr(CSR_UCODE_DRV_GP1_CLR, UCODE_SW_BIT_RFKILL);
    wr(CSR_UCODE_DRV_GP1_CLR, UCODE_BIT_CMD_BLOCKED);
    wr(CSR_INT, ~0u);

    /* `iwx_nic_init` */
    if (!apm_init()) {
        say_stop("its clock did not settle a second time");
        return false;
    }
    nic_config();
    mmio_write8(radio.regs + CSR_INT_COALESCING, HOST_INT_TIMEOUT_DEF);
    set_bits(CSR_MAC_SHADOW_REG_CTRL, 0x800FFFFFu);

    /* `iwx_enable_fwload_interrupt` */
    radio.intmask = INT_ALIVE | INT_FH_RX;
    wr(CSR_INT_MASK, radio.intmask);

    /* `iwx_ctxt_info_init`: two 32-bit writes, which the AX201 needs. */
    wr(CSR_CTXT_INFO_BA, (uint32_t)(radio.rings.bus + AT_CONTEXT));
    wr(CSR_CTXT_INFO_BA + 4u, (uint32_t)((radio.rings.bus + AT_CONTEXT) >> 32));

    if (!nic_lock()) {
        say_stop("the MAC would not wake to start the firmware");
        return false;
    }

    /* `iwx_set_ltr`, then the kick: the chip loads itself from here. */
    if (radio.device.integrated) {
        prph_write(HPM_MAC_LTR_CSR, HPM_MAC_LTR_ENABLE_ALL);
        prph_write(HPM_UMAC_LTR, LTR_250_US);
    } else {
        wr(0x0D4u, LTR_250_US);                     /* CSR_LTR_LONG_VAL_AD */
    }
    prph_write(UREG_CPU_INIT_RUN, 1);
    nic_unlock();
    return true;
}

/*---------------------------------------------------------- what it says */

static void say_alive(void)
{
    const struct iwx_alive *a = &radio.alive_says;
    struct say_line line;
    char text[32];

    iwx_version_text(a->lmac_major, a->lmac_minor, 0, text, sizeof(text));
    say_begin(&line);
    say_text(&line, "iwx: alive, firmware ");
    say_text(&line, text);
    say_text(&line, " (notification v");
    say_dec(&line, a->version);
    say_text(&line, "), UMAC ");
    say_dec(&line, a->umac_major);
    say_text(&line, ".");
    say_hex(&line, a->umac_minor, 8);
    say_reg(&line, ", error logs at ", a->lmac_error[0]);
    say_reg(&line, " and ", a->umac_error);
    say_send(console, &line);
}

static void say_packet(const struct iwx_rx_packet_view *v)
{
    struct say_line line;

    say_begin(&line);
    say_text(&line, "iwx: the chip says group ");
    say_hex(&line, v->group, 2);
    say_text(&line, " code ");
    say_hex(&line, v->code, 2);
    say_text(&line, ", ");
    say_dec(&line, v->payload_length);
    say_text(&line, " bytes");
    say_send(console, &line);
}

static void say_mac(struct say_line *line, const uint8_t mac[6])
{
    unsigned i;

    for (i = 0; i < 6u; i++) {
        if (i) say_text(line, ":");
        say_hex(line, mac[i], 2);
    }
}

/* The network stack's side (W8f4): its wire, the ring it attached, and
 * frames turned between Ethernet and 802.11. */
static struct {
    long      door;
    struct eth_ring *ring;
    long      ring_cap;
    bool      up;                   /* the station said the link is up */
    uint16_t  sequence;             /* the next data frame's */
    uint8_t   ether[ETH_RING_SLOT];
    uint8_t   frame[WIFI_RING_SLOT];
} wire = { .door = -1, .ring_cap = -1 };

/* LLC and SNAP with EAPOL's ethertype, 888Eh. */
static const uint8_t LLC_EAPOL[8] = { 0xaa, 0xaa, 0x03, 0x00, 0x00, 0x00, 0x88, 0x8e };

static void station_work(void);
static void wire_drain(void);
static void wire_link(bool up);
static void station_take(void);
static void station_keyed(void);

/* True while the firmware knows a network: joined, associating, associated
 * or taking a key. */
static bool knows_network(void)
{
    return radio.ctl.stage >= IWX_CTL_JOINED && radio.ctl.stage <= IWX_CTL_BUNDLES;
}

/* True while the firmware is being told of the association or given a key:
 * the station's requests wait in the ring, in their order. */
static bool firmware_busy(void)
{
    return radio.ctl.stage > IWX_CTL_JOINED && radio.ctl.stage <= IWX_CTL_BUNDLES &&
           radio.ctl.stage != IWX_CTL_ASSOCIATED;
}

static uint64_t tx_bus(unsigned at)
{
    return simulated ? (uint64_t)(radio.tx.mem + at) : radio.tx.bus + at;
}

/* The management queue emptied, before the firmware is given it. */
static void tx_reset(void)
{
    radio.tx_cur = radio.tx_tail = 0;
    memset((void *)(radio.tx.mem + AT_TX_COUNTS), 0, IWX_TX_COUNTS_BYTES);
}

/*
 * An 802.11 frame onto the management queue (`iwx_tx`): its head, body,
 * TFD and byte count written, then the write index moved. A management
 * frame goes at the network's lowest basic rate, and once associated a
 * data frame's rate is the firmware's rate scaling's. A data frame is
 * protected once the firmware holds the pairwise key. False for a frame
 * with no header, one too long, or a full queue.
 */
static bool tx_send(const uint8_t *frame, uint32_t length)
{
    unsigned slot = radio.tx_cur, next = (slot + 1u) % IWX_TX_SLOTS;
    unsigned header = iwx_tx_header_length(frame, length);
    unsigned head_at = AT_TX_HEADS + slot * IWX_TX_HEAD_MAX;
    unsigned body_at = AT_TX_BODIES + slot * IWX_TX_BODY_MAX;
    uint8_t *tfd = (uint8_t *)(radio.tx.mem + AT_TX_TFDS + slot * IWX_TFD_BYTES);
    uint8_t *count = (uint8_t *)(radio.tx.mem + AT_TX_COUNTS) + slot * 2u;
    uint32_t body;
    uint16_t entry;
    size_t head;
    bool data;

    if (header == 0 || length - header > IWX_TX_BODY_MAX || next == radio.tx_tail) {
        return false;
    }
    body = length - header;
    data = (frame[0] & 0x0cu) == 0x08u;
    head = iwx_tx_head(frame, length, header,
                       data && radio.ctl.stage >= IWX_CTL_ASSOCIATED ? 0 : iwx_tx_rate(&radio.ctl.bss),
                       radio.ctl.pairwise_key && data, (uint8_t)slot,
                       (uint8_t *)(radio.tx.mem + head_at));
    memcpy((void *)(radio.tx.mem + body_at), frame + header, body);
    iwx_tx_tfd(tx_bus(head_at), head, tx_bus(body_at), body, tfd);
    entry = iwx_tx_count(length, body ? 3u : 2u);
    count[0] = (uint8_t)entry;
    count[1] = (uint8_t)(entry >> 8);
    radio.tx_cur = next;

    if (simulated) {
        if (!iwxsim_transmit(&sim, tfd, entry, (uint8_t)slot)) say_stop(sim.why);
        return true;
    }
    /* The frame, its TFD and its count reach memory before the chip is told. */
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    wr(HBUS_TARG_WRPTR, IWX_MGMT_QUEUE << 16 | next);
    return true;
}

/* TX_CMD's notification: the queue done to its slot, and a frame the
 * access point did not acknowledge logged. */
static uint32_t refused;            /* sealed frames for us not taken */

/* Counts a frame sent, and at each power of two from 64 says how many were
 * sent again, at what rate, and how many arrived twice. */
static void say_sent(const struct iwx_tx_done *d)
{
    static unsigned long sent, again;
    struct say_line line;

    sent++;
    again += d->again;
    if (sent < 64u || (sent & (sent - 1u))) return;
    say_begin(&line);
    say_text(&line, "iwx: ");
    say_dec(&line, sent);
    say_text(&line, " frames sent, ");
    say_dec(&line, again);
    say_text(&line, " sent again, the last first at rate ");
    say_hex(&line, d->rate, 8);
    say_text(&line, " and on the air ");
    say_dec(&line, d->air_us);
    say_text(&line, " us; ");
    say_dec(&line, refused);
    say_text(&line, " refused, heard last at ");
    say_dec(&line, station.ring != NULL ? station.ring->rate : 0u);
    say_text(&line, " x 100 kb/s");
    say_send(console, &line);
}

static void tx_done(const struct iwx_rx_packet_view *v)
{
    struct iwx_tx_done d;
    struct say_line line;

    if (iwx_tx_done_read(v->payload, v->payload_length, &d) != IWX_OK) {
        say_packet(v);
        return;
    }
    radio.tx_tail = d.next;
    say_sent(&d);
    if (!d.sent) {
        say_begin(&line);
        say_text(&line, "iwx: a frame went unacknowledged, status ");
        say_hex(&line, d.status, 2);
        say_send(console, &line);
    }
    station_work();
    wire_drain();
}

/* One frame into the station's `up`, with the channel and signal it was
 * heard at; counted as dropped when the ring has no room. */
static void station_up(const uint8_t *frame, unsigned length, const struct iwx_mpdu *m)
{
    struct wifi_ring *r = station.ring;
    struct wifi_slot *slot;
    uint32_t write, read;

    if (r == NULL || !station.announced) {
        return;
    }
    write = r->up_write;
    read = wifi_ring_acquire(&r->up_read);
    if (wifi_ring_space(write, read) == 0) {
        r->up_dropped++;
        return;
    }
    memcpy(wifi_ring_up(r, write), frame, length);
    slot = &r->up_slot[write % WIFI_RING_SLOTS];
    slot->length = length;
    slot->kind = WIFI_UP_FRAME;
    slot->channel = m->channel;
    slot->rssi = (int8_t)(m->rssi < -128 ? -128 : m->rssi);
    wifi_ring_publish(&r->up_write, write + 1u);
    station.more = true;
}

/* A data frame for the stack, as Ethernet, into its ring and a wake. */
static void wire_to_stack(const uint8_t *frame, unsigned length)
{
    unsigned n = 0;
    uint32_t write, read;

    if (wire.ring == NULL || !wire.up ||
        ieee80211_to_ethernet(wire.ether, sizeof(wire.ether), frame, length, &n) != IEEE80211_OK ||
        n < 14u) {
        return;
    }
    write = wire.ring->in_write;
    read = eth_ring_acquire(&wire.ring->in_read);
    if (eth_ring_space(write, read) == 0) {
        return;
    }
    memcpy(eth_ring_in(wire.ring, write), wire.ether, n);
    wire.ring->in_length[write % ETH_RING_SLOTS] = n;
    eth_ring_publish(&wire.ring->in_write, write + 1u);
    (void)kosmos_net_wake();
}

/* A protected frame to this station that was not taken: the 1st, 2nd, 4th
 * and so on are logged, with the chip's status and how many there were. */
static void say_refused(const struct iwx_mpdu *m)
{
    struct say_line line;

    if (m->length < 24u || !(m->frame[1] & IEEE80211_FC_PROTECTED) ||
        memcmp(m->frame + 4, radio.ctl.mac, 6) != 0) {
        return;
    }
    refused++;
    if (refused & (refused - 1u)) return;
    say_begin(&line);
    say_text(&line, "iwx: refused an encrypted frame, status ");
    say_hex(&line, m->status, 8);
    say_text(&line, ", ");
    say_dec(&line, refused);
    say_text(&line, " so far");
    say_send(console, &line);
}

/*
 * A heard frame, opened, to whoever it is for: management frames and
 * EAPOL to the station, every other data frame to the stack. A data frame
 * in the clear once the pairwise key is held is dropped, since a network
 * that encrypts does not send in the clear.
 */
static void route(const struct iwx_mpdu *m)
{
    uint8_t *f = station.opened;
    unsigned n = iwx_rx_open(m, &station.keys, f, sizeof(station.opened)), header;

    if (n == 0) {
        say_refused(m);
        return;
    }
    if ((f[0] & 0x0cu) == 0x08u) {
        header = iwx_tx_header_length(f, n);
        if (header == 0 || n < header + sizeof(LLC_EAPOL) ||
            memcmp(f + header, LLC_EAPOL, sizeof(LLC_EAPOL)) != 0) {
            if (!(m->frame[1] & IEEE80211_FC_PROTECTED) && station.keys.pairwise.set) return;
            if (station.ring != NULL) station.ring->rate = m->rate;
            wire_to_stack(f, n);
            return;
        }
    }
    station_up(f, n, m);
}

/*
 * 802.11n's bundles. The access point asks for an agreement per TID, the
 * firmware is told, and the answer goes once it has. The frames of an
 * agreement are given out in order (`iwx_ba.h`).
 */
#define AGREEMENTS  2u
#define FRAME_PAGES (AGREEMENTS * IWX_BA_WINDOW * IWX_BA_FRAME_MAX / PAGE)

static struct {
    struct iwx_ba ba[AGREEMENTS];
    uint8_t (*bytes)[IWX_BA_FRAME_MAX];     /* AGREEMENTS windows of frames */
    struct iwx_ba_request asked[IWX_BA_TIDS];
    uint8_t  wanted, ended;                 /* a bit for each TID to act on */
    bool     making;                        /* the firmware is being told of `now` */
    struct iwx_ba_request now;
    uint16_t sequence;
} bundles;

static struct iwx_ba *agreement(unsigned tid, bool on)
{
    unsigned i;

    for (i = 0; i < AGREEMENTS; i++) {
        if (bundles.ba[i].on == on && (!on || bundles.ba[i].tid == tid)) return &bundles.ba[i];
    }
    return NULL;
}

/* Every agreement forgotten, as the network is left. */
static void bundles_forget(void)
{
    unsigned i;

    for (i = 0; i < AGREEMENTS; i++) bundles.ba[i].on = false;
    bundles.wanted = bundles.ended = 0;
    bundles.making = false;
}

static void bundles_answer(const struct iwx_ba_request *r, bool agreed)
{
    uint8_t frame[IWX_BA_ANSWER_BYTES];
    struct say_line line;

    iwx_ba_answer(r, agreed, radio.mac, radio.ctl.bss.bssid, bundles.sequence++, frame);
    (void)tx_send(frame, sizeof(frame));
    say_begin(&line);
    say_text(&line, agreed ? "iwx: bundles of " : "iwx: no bundles of ");
    say_dec(&line, r->window);
    say_text(&line, " frames agreed for priority ");
    say_dec(&line, r->tid);
    say_send(console, &line);
}

/* What the access point asked for or ended, once the firmware is free. */
static void bundles_work(void)
{
    struct iwx_ba *b;
    uint8_t waiting, tid;

    if (radio.ctl.stage != IWX_CTL_ASSOCIATED || station.keying) return;

    if (bundles.making) {
        bundles.making = false;
        b = agreement(0, false);
        if (radio.ctl.ba.id != IWX_BAID_REFUSED && b != NULL) {
            iwx_ba_start(b, (uint8_t)radio.ctl.ba.id, &bundles.now,
                         bundles.bytes + (b - bundles.ba) * IWX_BA_WINDOW);
            bundles_answer(&bundles.now, true);
        } else {
            bundles_answer(&bundles.now, false);
        }
    }

    waiting = bundles.wanted | bundles.ended;
    if (waiting == 0 || station.leave_pending) return;
    tid = (uint8_t)__builtin_ctz(waiting);

    /* A new request for a TID replaces its agreement. */
    b = agreement(tid, true);
    if (b != NULL) {
        iwx_ba_release(b, (uint16_t)((b->head + IWX_BA_WINDOW) & 0xfffu), route);
        b->on = false;
        bundles.ended &= (uint8_t)~(1u << tid);
        (void)iwx_ctl_no_bundles(&radio.ctl, tid);
        return;
    }
    bundles.ended &= (uint8_t)~(1u << tid);
    if (!(bundles.wanted & 1u << tid)) return;
    bundles.wanted &= (uint8_t)~(1u << tid);
    bundles.now = bundles.asked[tid];
    if (bundles.bytes == NULL) {
        long region = kosmos_mem_create(FRAME_PAGES);
        long at = region < 0 ? region : kosmos_mem_map(region);

        if (at > 0) bundles.bytes = (uint8_t (*)[IWX_BA_FRAME_MAX])(uintptr_t)at;
    }
    if (bundles.bytes == NULL || agreement(0, false) == NULL) {
        bundles_answer(&bundles.now, false);
        return;
    }
    bundles.making = iwx_ctl_bundles(&radio.ctl, tid, bundles.now.first, bundles.now.window);
}

/* An agreement asked for or ended by the network's access point. */
static bool bundles_asked(const struct iwx_mpdu *m)
{
    struct iwx_ba_request r;
    uint8_t tid;

    if (m->length < 24u || !radio.ctl.bss.ht || memcmp(m->frame + 4, radio.mac, 6) != 0 ||
        memcmp(m->frame + 10, radio.ctl.bss.bssid, 6) != 0) {
        return false;
    }
    if (iwx_ba_request_read(m->frame, m->length, &r)) {
        bundles.asked[r.tid] = r;
        bundles.wanted |= (uint8_t)(1u << r.tid);
        return true;
    }
    if (iwx_ba_ended(m->frame, m->length, &tid)) {
        bundles.ended |= (uint8_t)(1u << tid);
        return true;
    }
    return false;
}

static struct iwx_ba *agreement_numbered(unsigned id)
{
    unsigned i;

    for (i = 0; i < AGREEMENTS; i++) {
        if (bundles.ba[i].on && bundles.ba[i].id == id) return &bundles.ba[i];
    }
    return NULL;
}

/* A frame from the network the firmware knows, in its order. */
static void arrived(const struct iwx_mpdu *m)
{
    struct iwx_ba *b = agreement_numbered(m->reorder >> 24 & 0x7fu);

    if (bundles_asked(m)) return;
    if (b != NULL && (m->frame[0] & 0xfcu) == 0x88u && !(m->frame[4] & 1u)) {
        iwx_ba_frame(b, m, route);
    } else {
        route(m);
    }
}

/* FRAME_RELEASE and BAR_FRAME_RELEASE: nothing before a number will come. */
static bool released(const struct iwx_rx_packet_view *v)
{
    const uint8_t *p = v->payload;
    struct iwx_ba *b;
    uint16_t next;

    if (v->group != 0 || v->payload_length < 4u) return false;
    if (v->code == IWX_FRAME_RELEASE) {
        b = agreement_numbered(p[0]);
        next = (uint16_t)(p[2] | p[3] << 8);
    } else if (v->code == IWX_BAR_FRAME_RELEASE && v->payload_length >= 8u) {
        b = agreement_numbered(p[7] & 0x3fu);
        next = (uint16_t)(p[4] | p[5] << 8);
    } else {
        return false;
    }
    if (b != NULL) iwx_ba_release(b, next & 0xfffu, route);
    return true;
}

/* A frame the chip heard. A beacon's network is kept for a join. During
 * the station's scan, or once the firmware knows a network, the frame goes
 * up the ring, and the network's answer to the association starts telling
 * the firmware; during the driver's own scan, a network is logged the
 * first time. */
static void heard(const struct iwx_rx_packet_view *v)
{
    struct iwx_mpdu m;
    struct ieee80211_bss bss;
    struct ieee80211_assoc_resp answer;
    struct iwx_join_bss known;
    struct say_line line;
    char name[IEEE80211_SSID_MAX + 1];
    bool first = false;
    unsigned i;

    if (iwx_mpdu_read(v->payload, v->payload_length, &m) != IWX_OK) {
        return;
    }
    if (ieee80211_parse_beacon(m.frame, m.length, m.rssi, &bss) == IEEE80211_OK) {
        iwx_bss_from_beacon(&bss, &m, &known);
        first = iwx_heard_add(&radio.heard, &known);
    }
    if (radio.ctl.scan_channel != 0 || knows_network()) {
        arrived(&m);
        if (radio.ctl.stage == IWX_CTL_JOINED &&
            ieee80211_parse_assoc_resp(m.frame, m.length, &answer) == IEEE80211_OK &&
            answer.status == 0 && answer.aid != 0 &&
            memcmp(answer.from, radio.ctl.bss.bssid, 6) == 0) {
            station.aid = answer.aid;
            station_work();
        }
        return;
    }
    if (!first) {
        return;
    }

    for (i = 0; i < bss.ssid_length; i++) {
        name[i] = bss.ssid[i] >= 0x20u && bss.ssid[i] < 0x7Fu ? (char)bss.ssid[i] : '?';
    }
    name[i] = '\0';

    say_begin(&line);
    say_text(&line, "iwx: channel ");
    say_dec(&line, m.channel);
    say_text(&line, ": ");
    say_text(&line, bss.hidden || bss.ssid_length == 0 ? "(hidden)" : name);
    say_text(&line, " ");
    say_mac(&line, bss.bssid);
    say_text(&line, bss.rsn.present ? " WPA2 " : bss.capability & IEEE80211_CAP_PRIVACY ? " secured " : " open ");
    say_text(&line, "-");
    say_dec(&line, (unsigned long)-m.rssi);
    say_text(&line, " dBm");
    say_send(console, &line);
}

/* What the firmware sends with every beacon once associated. */
static bool every_beacon(const struct iwx_rx_packet_view *v)
{
    return (v->group == 0 && v->code == IWX_STATISTICS_NOTIFICATION) ||
           (v->group == IWX_DATA_PATH_GROUP && v->code == IWX_BEACON_FILTER_IN_NOTIF);
}

/* One receive buffer's packets: the alive read, frames heard, the rest to
 * the controller, and anything it does not want named. */
static void rx_packets(const uint8_t *buffer, size_t room)
{
    struct iwx_rx_packet_view v;
    size_t at = 0;

    while (iwx_rx_packet(buffer, room, &at, &v)) {
        if (v.group == 0 && v.code == IWX_RX_MPDU_CMD) {
            heard(&v);
        } else if (v.group == 0 && v.code == IWX_TX_CMD && v.qid == IWX_MGMT_QUEUE) {
            tx_done(&v);
        } else if (v.group == 0 && v.code == IWX_ALIVE_CMD) {
            if (iwx_alive_read(v.payload, v.payload_length, &radio.alive_says)
                != IWX_OK) {
                say_packet(&v);
                say(console, "iwx: an alive of a size no version has");
            } else if (radio.alive_says.status != IWX_ALIVE_STATUS_OK) {
                struct say_line line;

                say_begin(&line);
                say_text(&line, "iwx: alive, but its status is ");
                say_hex(&line, radio.alive_says.status, 4);
                say_text(&line, " where 0xcafe is good");
                say_send(console, &line);
            } else {
                radio.alive = true;
                say_alive();
                iwx_ctl_start(&radio.ctl, &facts);
            }
        } else if (v.group == IWX_MAC_CONF_GROUP && v.code == IWX_CHANNEL_SWITCH_START) {
            radio.moved = knows_network();
        } else if (released(&v)) {
            continue;
        } else if (!iwx_ctl_packet(&radio.ctl, &v) && !every_beacon(&v)) {
            say_packet(&v);
        }
    }
}

static void say_ready(void)
{
    const struct iwx_nvm *n = &radio.ctl.nvm;
    uint32_t w0, w1;
    uint8_t mac[6];
    char country[3] = { (char)(radio.ctl.mcc >> 8), (char)radio.ctl.mcc, '\0' };
    struct say_line line;

    say_begin(&line);
    say_text(&line, "iwx: ready, ");
    say_text(&line, n->band_24 && n->band_52 ? "2.4 and 5 GHz" : n->band_52 ? "5 GHz" : "2.4 GHz");
    say_text(&line, n->he ? ", 11ax, " : n->vht ? ", 11ac, " : ", ");
    say_dec(&line, n->channels);
    say_text(&line, " channels, ");
    say_dec(&line, (unsigned long)__builtin_popcount(n->tx_chains));
    say_text(&line, " antennas, country ");
    say_text(&line, country);
    say_send(console, &line);

    if (simulated) {
        iwx_mac_from_csr(sim.strap[0], sim.strap[1], mac);
        memcpy(radio.mac, mac, 6);
    } else if (nic_lock()) {
        w0 = rd(CSR_MAC_ADDR_STRAP);
        w1 = rd(CSR_MAC_ADDR_STRAP + 4u);
        iwx_mac_from_csr(w0, w1, mac);
        if (!iwx_mac_valid(mac)) {
            iwx_mac_from_csr(rd(CSR_MAC_ADDR_OTP), rd(CSR_MAC_ADDR_OTP + 4u), mac);
        }
        nic_unlock();
        memcpy(radio.mac, mac, 6);
    } else {
        return;
    }

    say_begin(&line);
    say_text(&line, "iwx: MAC address ");
    say_mac(&line, mac);
    say_send(console, &line);
}

static void say_scanned(void)
{
    struct say_line line;

    say_begin(&line);
    say_text(&line, "iwx: scan complete, ");
    say_dec(&line, radio.heard.count);
    say_text(&line, radio.heard.count == 1 ? " network from " : " networks from ");
    say_dec(&line, radio.heard.beacons);
    say_text(&line, " beacons");
    if (radio.ctl.scan_status != 1) {
        say_text(&line, ", status ");
        say_dec(&line, radio.ctl.scan_status);
    }
    say_send(console, &line);
}

static void station_finish(struct wifi_ring *r, unsigned kind, int result)
{
    station.more = true;
    if (result == 0) {
        wifi_ring_publish(&r->done, r->done + 1u);
        return;
    }
    r->failed_kind = kind;
    r->failed_result = result;
    wifi_ring_publish(&r->failed, r->failed + 1u);
}

/* The tune asked for, scanned once the chip is free. A channel the NVM
 * does not allow fails the tune. */
static void station_tune(void)
{
    uint8_t channel = station.pending;

    if (channel == 0 || radio.ctl.stage != IWX_CTL_READY || station.ring == NULL) {
        return;
    }
    station.pending = 0;
    if (!iwx_ctl_scan(&radio.ctl, radio.mac, channel)) {
        station_finish(station.ring, WIFI_DOWN_TUNE, -1);
        return;
    }
    station.ring->channel = channel;
    station_finish(station.ring, WIFI_DOWN_TUNE, 0);
}

static void say_network(const char *what, const struct iwx_join_bss *bss)
{
    struct say_line line;

    say_begin(&line);
    say_text(&line, what);
    say_mac(&line, bss->bssid);
    say_text(&line, " on channel ");
    say_dec(&line, bss->channel);
    say_send(console, &line);
}

/*
 * What the station asked for, once the chip can do it. Joined, a leave
 * undoes the join once the management queue is empty, so a frame sent
 * before it goes out first, and a tune to its channel is already done.
 * Ready, a join comes before a tune, so a tune to the network's channel
 * finds it joined.
 */
static void station_work(void)
{
    const struct iwx_join_bss *bss;

    if (station.ring == NULL) {
        return;
    }
    if (radio.ctl.stage == IWX_CTL_JOINED && station.aid != 0 && !station.leave_pending) {
        bss = iwx_heard_find(&radio.heard, radio.ctl.bss.bssid);
        if (bss == NULL || !iwx_ctl_associate(&radio.ctl, bss, station.aid)) {
            if (radio.ctl.stage == IWX_CTL_FAILED) return;
            say(console, "iwx: asked to associate with a network the firmware "
                         "doesn't know");
        }
        station.aid = 0;
        return;
    }
    if (radio.ctl.stage == IWX_CTL_JOINED || radio.ctl.stage == IWX_CTL_ASSOCIATED) {
        if (station.leave_pending && radio.tx_cur == radio.tx_tail) {
            station.leave_pending = false;
            (void)iwx_ctl_leave(&radio.ctl);
        } else if (station.pending == radio.ctl.bss.channel) {
            station.pending = 0;
            station.ring->channel = radio.ctl.bss.channel;
            station_finish(station.ring, WIFI_DOWN_TUNE, 0);
        }
        return;
    }
    if (radio.ctl.stage != IWX_CTL_READY) {
        return;
    }
    station.leave_pending = false;
    station.aid = 0;
    if (station.join_pending) {
        station.join_pending = false;
        bss = iwx_heard_find(&radio.heard, station.join_bssid);
        tx_reset();
        if (bss != NULL && iwx_ctl_join(&radio.ctl, radio.mac, bss, tx_bus(AT_TX_TFDS),
                                        tx_bus(AT_TX_COUNTS))) {
            return;
        }
        station.held_length = 0;
        say(console, "iwx: asked to join a network no scan found, or on a "
                     "channel the NVM refuses");
    }
    station_tune();
}

/*
 * What a new stage asks of the driver: ready, logged and a scan started;
 * the first scan done, logged; then what the station is waiting on. A
 * join, its association and its undoing are logged. False when the
 * controller failed.
 */
static bool on_stage(enum iwx_ctl_stage stage)
{
    if (stage == IWX_CTL_FAILED) {
        say_stop(radio.ctl.why);
        return false;
    }
    if (stage == IWX_CTL_JOINED) {
        knew_network = true;
        say_network("iwx: the firmware knows the network ", &radio.ctl.bss);
        if (station.held_length != 0 && !tx_send(station.held, station.held_length)) {
            say(console, "iwx: the authentication frame did not fit the management queue");
        }
        station.held_length = 0;
        station_work();
        return true;
    }
    if (stage == IWX_CTL_ASSOCIATED && !station.keying) {
        say_network("iwx: the firmware joined ", &radio.ctl.bss);
        station_take();
        return true;
    }
    if (stage != IWX_CTL_READY) {
        return true;
    }
    if (knew_network) {
        knew_network = false;
        say_network("iwx: the firmware forgot the network ", &radio.ctl.bss);
    }
    if (radio.ctl.scans == 0) {
        say_ready();
        memset(&radio.heard, 0, sizeof(radio.heard));
        if (!iwx_ctl_scan(&radio.ctl, radio.mac, 0)) {
            say_stop(radio.ctl.why);
            return false;
        }
        return true;
    }
    if (radio.ctl.scans == 1 && radio.ctl.scan_channel == 0) {
        say_scanned();
    }
    station_work();
    return true;
}

/* The radio's words, once it is ready: its address and ids written before
 * READY is published, and the station told. A station not attached yet is
 * told once, since it attaches when it first hears of a radio. */
static void station_announce(void)
{
    struct wifi_ring *r = station.ring;
    unsigned i;

    if (station.announced || radio.ctl.scans == 0) {
        return;
    }
    if (r == NULL || station.orphan) {
        if (!station.called && station.pulse >= 0) {
            station.called = true;
            (void)kosmos_pulse(station.pulse, WIFI_PULSE_DRIVER, 1);
        }
        return;
    }
    for (i = 0; i < 6u; i++) {
        r->address[i] = radio.mac[i];
    }
    r->vendor = 0x8086u;
    r->product = radio.pci_id;
    r->bands = (radio.ctl.nvm.band_24 ? WIFI_BAND_24 : 0u)
               | (radio.ctl.nvm.band_52 ? WIFI_BAND_5 : 0u);
    if (facts.baid && radio.ctl.nvm.ht) {
        r->ht_capabilities = HT_NO_SAVING | HT_SHORT_GUARD_20 | HT_RX_STBC;
        r->ht_ampdu = HT_BUNDLE_64K | HT_GAP_4US;
        r->ht_streams = (uint8_t)iwx_rx_streams(&facts, &radio.ctl.nvm);
    }
    r->channel = 0;
    r->generation++;
    wifi_ring_publish(&r->radio, WIFI_RADIO_READY);
    station.announced = true;
    if (station.pulse >= 0) {
        (void)kosmos_pulse(station.pulse, WIFI_PULSE_RADIO, 1);
    }
}

/* A frame from the station: an association request says whether 802.11n is
 * asked for, which the firmware is told of once associated. */
static bool station_frame(const uint8_t *frame, uint32_t length)
{
    if (radio.ctl.stage == IWX_CTL_JOINED && ieee80211_asks_ht(frame, length)) {
        radio.ctl.bss.ht = true;
    }
    return tx_send(frame, length);
}

/* An authentication frame's BSSID, its third address. */
static bool authentication_to(const uint8_t *frame, uint32_t length, uint8_t bssid[6])
{
    if (length < 24u || frame[0] != 0xb0u) {
        return false;
    }
    memcpy(bssid, frame + 16, 6);
    return true;
}

/* A key the firmware took: its receive counters started, the request
 * done, and logged. */
static void station_keyed(void)
{
    struct say_line line;

    station.keying = false;
    iwx_rx_key_set(station.key_pairwise ? &station.keys.pairwise
                                        : &station.keys.group[station.key_index],
                   station.key_pairwise ? 0 : station.key_rsc);
    if (station.ring != NULL) station_finish(station.ring, WIFI_DOWN_KEY, 0);
    say_begin(&line);
    say_text(&line, station.key_pairwise ? "iwx: the firmware holds the pairwise key"
                                         : "iwx: the firmware holds group key ");
    if (!station.key_pairwise) say_dec(&line, station.key_index);
    say_send(console, &line);
}

/* A key from the ring, its slot wiped once read: CCMP's 16 bytes, given
 * to the firmware once it is associated. False for any other key. */
static bool station_key(uint8_t *at, uint32_t length)
{
    struct wifi_key key;
    unsigned i;
    bool taken;

    memset(&key, 0, sizeof(key));
    if (length >= sizeof(key)) memcpy(&key, at, sizeof(key));
    memset(at, 0, length < WIFI_RING_SLOT ? length : WIFI_RING_SLOT);

    taken = length >= sizeof(key) && key.cipher == 4u && key.length == 16u &&
            iwx_ctl_key(&radio.ctl, key.pairwise != 0, key.index, key.key);
    if (taken) {
        station.keying = true;
        station.key_pairwise = key.pairwise != 0;
        station.key_index = key.index;
        station.key_rsc = 0;
        for (i = 0; i < 6u; i++) station.key_rsc |= (uint64_t)key.rsc[i] << (8u * i);
    }
    memset(&key, 0, sizeof(key));
    return taken;
}

/* The station's network left: its keys forgotten and the link down, and the
 * firmware told once what was queued has gone out (`station_work`). */
static void station_leave(void)
{
    station.join_pending = false;
    station.aid = 0;
    station.leave_pending = true;
    station.ring->rate = 0;
    memset(&station.keys, 0, sizeof(station.keys));
    bundles_forget();
    wire_link(false);
}

/*
 * `wifid`'s requests, in its order. A tune is scanned when the chip is
 * free, a later tune replacing one not yet begun. Once the firmware knows
 * the network, a frame goes on the management queue. Before then an
 * authentication frame is held while the firmware is told its network,
 * and any other frame is dropped, since the firmware sends its own
 * probes. While the firmware is told of the association or given a key,
 * the rest wait in the ring, so a key never overtakes the frame before it.
 * A key is given once associated; a join says the link is up, and a leave
 * makes the firmware forget, keys first.
 */
static void station_take(void)
{
    struct wifi_ring *r = station.ring;
    uint32_t read, write;

    if (r == NULL || !station.announced) {
        return;
    }
    read = r->down_read;
    write = wifi_ring_acquire(&r->down_write);

    for (; read != write && !firmware_busy(); read++) {
        const struct wifi_slot *slot = &r->down_slot[read % WIFI_RING_SLOTS];
        struct wifi_tune tune;
        struct wifi_join join;

        switch (slot->kind) {
        case WIFI_DOWN_TUNE:
            memcpy(&tune, wifi_ring_down(r, read), sizeof(tune));
            if (slot->length < sizeof(tune) || tune.channel == 0 || tune.channel > 255u) {
                station_finish(r, WIFI_DOWN_TUNE, -1);
                break;
            }
            station.pending = (uint8_t)tune.channel;
            break;
        case WIFI_DOWN_FRAME:
            if (knows_network()) {
                station_finish(r, slot->kind,
                               station_frame(wifi_ring_down(r, read), slot->length) ? 0 : -1);
                break;
            }
            if (slot->length <= sizeof(station.held) &&
                authentication_to(wifi_ring_down(r, read), slot->length, station.join_bssid)) {
                memcpy(station.held, wifi_ring_down(r, read), slot->length);
                station.held_length = slot->length;
                station.join_pending = true;
            }
            station_finish(r, slot->kind, 0);
            break;
        case WIFI_DOWN_KEY:
            if (!station_key(wifi_ring_down(r, read), slot->length)) {
                station_finish(r, slot->kind, -1);
            }
            break;
        case WIFI_DOWN_JOIN:
            memcpy(&join, wifi_ring_down(r, read), sizeof(join));
            if (slot->length < sizeof(join) || join.aid == 0 || !knows_network() ||
                memcmp(join.bssid, radio.ctl.bss.bssid, 6) != 0 ||
                (radio.ctl.aid != 0 && radio.ctl.aid != join.aid)) {
                station_finish(r, slot->kind, -1);
                break;
            }
            if (radio.ctl.stage == IWX_CTL_JOINED) station.aid = join.aid;
            wire_link(true);
            station_finish(r, slot->kind, 0);
            break;
        case WIFI_DOWN_LEAVE:
            station_leave();
            station_finish(r, slot->kind, 0);
            break;
        default:
            station_finish(r, slot->kind, -1);
            break;
        }
        wifi_ring_publish(&r->down_read, read + 1u);
    }
    station_work();
}

/* A station that ended: its network left, and the next one asked for its
 * ring. The old ring stays mapped until then, and nothing in it is taken. */
static void station_look(void)
{
    uint64_t now = kosmos_ticks();

    if (station.ring == NULL || station.orphan || now - station.looked_at < radio.hz) {
        return;
    }
    station.looked_at = now;
    if (kosmos_process_ended(station.pid)) {
        say(console, "iwx: the Wi-Fi station ended; leaving its network");
        station_leave();
        station.orphan = true;
        station.announced = station.called = false;
    }
}

/* WIFI_RADIO_OP_ATTACH: the station's ring mapped, checked and kept. A
 * second station is refused while the first one's process lives. */
static void station_attach(const struct message *msg, uint64_t sender, long cap)
{
    struct wifi_radio_request req;
    struct wifi_radio_reply rep;
    struct sender_info who;
    struct message out;
    long at;

    memset(&req, 0, sizeof(req));
    memset(&rep, 0, sizeof(rep));
    if (msg->length >= sizeof(req)) {
        memcpy(&req, msg->data, sizeof(req));
    }

    if (msg->length < sizeof(req) || req.op != WIFI_RADIO_OP_ATTACH) {
        rep.error = WIFI_RADIO_ERR_BAD_OP;
    } else if (station.ring != NULL && !kosmos_process_ended(station.pid)) {
        rep.error = WIFI_RADIO_ERR_TAKEN;
    } else {
        at = cap < 0 ? -1 : kosmos_mem_map(cap);
        if (at < 0 || !wifi_ring_valid((const struct wifi_ring *)(uintptr_t)at)) {
            if (at >= 0) {
                (void)kosmos_share_unmap((unsigned long)at, WIFI_RING_PAGES);
            }
            rep.error = WIFI_RADIO_ERR_NO_RING;
        } else {
            if (station.ring != NULL) {
                if (!station.orphan) station_leave();
                (void)kosmos_share_unmap((unsigned long)(uintptr_t)station.ring, WIFI_RING_PAGES);
                (void)kosmos_cap_drop(station.ring_cap);
            }
            station.ring = (struct wifi_ring *)(uintptr_t)at;
            station.ring_cap = cap;
            station.pid = kosmos_sender(&who) == 0 ? who.id : 0;
            station.announced = station.orphan = false;
            station.pending = 0;
            station.ring->driver = (uint32_t)kosmos_self();
            station_announce();
            rep.radio = station.ring->radio;
            rep.generation = 1;
            say(console, station.announced ? "iwx: the Wi-Fi station attached; "
                                             "offering it the radio"
                                           : "iwx: the Wi-Fi station attached; no radio yet");
        }
    }

    if (cap >= 0 && cap != station.ring_cap) {
        (void)kosmos_cap_drop(cap);
    }
    memset(&out, 0, sizeof(out));
    out.tag = msg->tag;
    out.length = sizeof(rep);
    memcpy(out.data, &rep, sizeof(rep));
    (void)kosmos_reply(sender, &out);
}

/* The door's turn, every pass: requests answered, the ring's requests
 * taken, the radio announced, and the station told of frames heard. */
/* The link the stack sees: up from the station's join to its leave. */
static void wire_link(bool up)
{
    wire.up = up;
    if (wire.ring != NULL) wire.ring->link = up ? ETH_LINK_UP : ETH_LINK_DOWN;
}

/*
 * What the stack put in `out`, each Ethernet frame made a data frame to
 * the access point and sent, while the queue has room; the rest wait for
 * a slot. Before the link is up a frame has nowhere to go and is stepped
 * over.
 */
static void wire_drain(void)
{
    uint32_t read, write;

    if (wire.ring == NULL) {
        return;
    }
    read = wire.ring->out_read;
    write = eth_ring_acquire(&wire.ring->out_write);
    while (eth_ring_ready(write, read) > 0) {
        uint32_t length = wire.ring->out_length[read % ETH_RING_SLOTS];
        unsigned n;

        if (wire.up && length >= 14u && length <= ETH_RING_SLOT) {
            if ((radio.tx_cur + 1u) % IWX_TX_SLOTS == radio.tx_tail) break;
            n = ieee80211_from_ethernet(wire.frame, sizeof(wire.frame), eth_ring_out(wire.ring, read),
                                        length, radio.ctl.bss.bssid, wire.sequence);
            if (n != 0 && tx_send(wire.frame, n)) wire.sequence = (wire.sequence + 1u) & 0xfffu;
        }
        read++;
    }
    eth_ring_publish(&wire.ring->out_read, read);
}

/* The stack's request on the wire: an attach takes its ring, letting go
 * of one held before, and a send drains it. The radio is an adapter once
 * its first scan is done, joined or not. */
static void wire_answer(const struct message *msg, uint64_t sender, long cap)
{
    struct eth_request req;
    struct eth_reply rep;
    struct message out;
    long at;

    memset(&req, 0, sizeof(req));
    memset(&rep, 0, sizeof(rep));
    if (msg->length >= sizeof(req)) memcpy(&req, msg->data, sizeof(req));
    else rep.error = ETH_ERR_BAD_OP;
    if (rep.error == ETH_OK && radio.ctl.scans == 0) rep.error = ETH_ERR_NO_ADAPTER;

    if (rep.error == ETH_OK && req.op == ETH_OP_ATTACH) {
        at = cap < 0 ? -1 : kosmos_mem_map(cap);
        if (at < 0 || !eth_ring_valid((struct eth_ring *)(uintptr_t)at)) {
            if (at >= 0) (void)kosmos_share_unmap((unsigned long)at, (ETH_RING_REGION + 4095u) / 4096u);
            rep.error = ETH_ERR_NO_RING;
        } else {
            if (wire.ring != NULL &&
                kosmos_share_unmap((unsigned long)(uintptr_t)wire.ring,
                                   (ETH_RING_REGION + 4095u) / 4096u) == 0) {
                (void)kosmos_cap_drop(wire.ring_cap);
            }
            wire.ring = (struct eth_ring *)(uintptr_t)at;
            wire.ring_cap = cap;
            cap = -1;
            wire_link(wire.up);
            say(console, "iwx: the network stack has the radio");
        }
    } else if (rep.error == ETH_OK && req.op == ETH_OP_SEND) {
        if (wire.ring == NULL) rep.error = ETH_ERR_NO_RING;
        else wire_drain();
    } else if (rep.error == ETH_OK) {
        rep.error = ETH_ERR_BAD_OP;
    }
    if (rep.error == ETH_OK) {
        rep.present = 1;
        rep.mtu = 1514u;
        rep.kind = ETH_KIND_RADIO;
        memcpy(rep.mac, radio.mac, sizeof(rep.mac));
    }
    /* A ring not taken is not kept: the stack asks every second while it
     * has no wire, and each ask brings the capability again. */
    if (cap >= 0) (void)kosmos_cap_drop(cap);

    memset(&out, 0, sizeof(out));
    out.tag = msg->tag;
    out.length = sizeof(rep);
    memcpy(out.data, &rep, sizeof(rep));
    (void)kosmos_reply(sender, &out);
}

static void wire_serve(void)
{
    struct message msg;
    uint64_t sender = 0;

    while (wire.door >= 0 && kosmos_receive(wire.door, &msg, &sender, 1, 0) == 0) {
        wire_answer(&msg, sender, msg.cap_plus_one > 0 ? (long)msg.cap_plus_one - 1 : -1);
    }
}

static void station_serve(void)
{
    struct message msg;
    uint64_t sender = 0;

    /* A key's command can be sent and answered between two looks at the
     * stage, so its end is looked for here. */
    if (station.keying && radio.ctl.stage == IWX_CTL_ASSOCIATED) {
        station_keyed();
        station_take();
    }
    bundles_work();
    station_look();

    while (station.door >= 0 && kosmos_receive(station.door, &msg, &sender, 1, 0) == 0) {
        if (msg.tag != KOSMOS_PULSE_TAG) {
            station_attach(&msg, sender, msg.cap_plus_one > 0 ? (long)msg.cap_plus_one - 1 : -1);
        }
    }
    station_announce();
    station_take();
    if (station.orphan) {
        station_work();
    }
    if (station.more && station.pulse >= 0) {
        station.more = false;
        (void)kosmos_pulse(station.pulse, WIFI_PULSE_MORE, 1);
    }
    wire_serve();
}

/* The next command of the sequence onto the command queue, if one is due:
 * its bytes in its slot, a TFD pointing at them, and the write index moved. */
static void cmd_send(void)
{
    unsigned slot = radio.cmd_cur;
    unsigned at = AT_CMD_BYTES + slot * CMD_SLOT;
    uint8_t *bytes;
    size_t n;

    if (!iwx_ctl_next(&radio.ctl, (uint8_t)slot, &cmd)) {
        return;
    }
    if (IWX_CMD_HEADER + cmd.length > CMD_SLOT) {
        at = AT_CMD_LONG;
    }
    bytes = simulated ? sim_cmd : (uint8_t *)(radio.rings.mem + at);
    n = iwx_cmd_bytes(&cmd, (uint8_t)slot, 0, bytes);
    if (simulated) {
        radio.cmd_cur = (slot + 1u) % IWX_TX_QUEUE_SIZE;
        if (!iwxsim_command(&sim, bytes, n)) {
            say_stop(sim.why);
        }
        return;
    }
    iwx_cmd_tfd(radio.rings.bus + at, n,
                (uint8_t *)(radio.rings.mem + AT_CMD_QUEUE + slot * TFD_BYTES));
    radio.cmd_cur = (slot + 1u) % IWX_TX_QUEUE_SIZE;
    radio.sent_at = kosmos_ticks();
    /* The bytes and the TFD reach memory before the chip is told. */
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    wr(HBUS_TARG_WRPTR, radio.cmd_cur);
}

static void rx_buffer(unsigned index)
{
    rx_packets((const uint8_t *)(radio.rx.mem + (uintptr_t)index * PAGE), PAGE);
}

/* `iwx_notif_intr`: every buffer the chip has closed, and the write
 * index handed back one short and a multiple of eight, as it wants. */
static void rx_drain(void)
{
    const uint8_t *status = (const uint8_t *)(radio.rings.mem + AT_RX_STATUS);
    unsigned hw = get_le16(status) & 0xFFFu & (RX_BUFFERS - 1u);

    while (radio.rx_cur != hw) {
        rx_buffer(radio.rx_cur);
        radio.rx_cur = (radio.rx_cur + 1u) % RX_BUFFERS;
    }

    hw = hw == 0 ? RX_BUFFERS - 1u : hw - 1u;
    wr(RFH_Q0_FRBDCB_WIDX_TRG, hw & ~7u);
}

/*
 * `iwx_intr` without the ICT, which comes after alive (`iwx_post_alive`):
 * the causes read, acknowledged, and acted on. False on an error the chip
 * cannot go on from.
 */
static bool service(void)
{
    uint32_t r1, r2;

    wr(CSR_INT_MASK, 0);
    r1 = rd(CSR_INT);

    if (r1 == 0xFFFFFFFFu || (r1 & 0xFFFFFFF0u) == 0xA5A5A5A0u) {
        say_stop("the chip went away");
        return false;
    }

    r2 = rd(CSR_FH_INT_STATUS);

    if (r1 == 0 && r2 == 0) {
        wr(CSR_INT_MASK, radio.intmask);
        return true;
    }

    wr(CSR_INT, r1 | ~radio.intmask);

    if ((r1 & INT_ALIVE) != 0) {
        /* The firmware has configured the receive ring: hand it over. */
        rx_desc_fill();
        wr(RFH_Q0_FRBDCB_WIDX_TRG, 8);
    }

    if ((r1 & INT_RF_KILL) != 0) {
        say(console, (rd(CSR_GP_CNTRL) & GP_CNTRL_HW_RF_KILL_SW) == 0
                     ? "iwx: the radio's switch is off"
                     : "iwx: the radio's switch is on");
    }

    if ((r1 & INT_SW_ERR) != 0) {
        say_stop("the firmware stopped with an error");
        return false;
    }

    if ((r1 & INT_HW_ERR) != 0) {
        say_stop("the chip reported a hardware error");
        return false;
    }

    if ((r1 & INT_FH_TX) != 0) {
        wr(CSR_FH_INT_STATUS, FH_INT_TX_MASK);
    }

    /* The periodic interrupt is a second look 8 ms after a frame, for one
     * that arrived while the first was read. */
    if ((r1 & (INT_FH_RX | INT_SW_RX | INT_RX_PERIODIC)) != 0) {
        bool heard = (r1 & (INT_FH_RX | INT_SW_RX)) != 0;

        if (heard) {
            wr(CSR_FH_INT_STATUS, FH_INT_RX_MASK);
        }
        mmio_write8(radio.regs + CSR_INT_PERIODIC, 0);
        if (heard) {
            mmio_write8(radio.regs + CSR_INT_PERIODIC, 0xFFu);
        }
        rx_drain();
    }

    /* `iwx_enable_interrupts`, once the firmware runs. */
    if (radio.alive) {
        radio.intmask = INT_RUNNING;
    }

    wr(CSR_INT_MASK, radio.intmask);
    return true;
}

static unsigned long ticks_of_ms(unsigned ms)
{
    return (ms * radio.tick_hz + 999u) / 1000u + 1u;
}

/* How work was found: by an interrupt, or by a timed look. Said once,
 * after 64, with what the chip holds of its interrupt settings. */
static void say_woken(bool interrupted)
{
    static unsigned long by_interrupt, by_look;
    struct say_line line;

    if (interrupted) by_interrupt++; else by_look++;
    if (by_interrupt + by_look != 64u) return;
    say_begin(&line);
    say_text(&line, "iwx: work found ");
    say_dec(&line, by_interrupt);
    say_text(&line, " times by an interrupt and ");
    say_dec(&line, by_look);
    say_text(&line, " by looking; claim ");
    say_dec(&line, (unsigned long)(radio.irq < 0 ? 0 : radio.irq));
    say_reg(&line, ", mask ", rd(CSR_INT_MASK));
    if (nic_lock()) {
        say_reg(&line, ", kind ", prph_read(UREG_CHICK));
        nic_unlock();
    }
    say_reg(&line, ", MSI-X ", rd(0x2804u));
    say_reg(&line, " ", rd(0x280Cu));
    say_send(console, &line);
}

/*
 * Wait for the interrupt or a message at either door, and look at the
 * registers anyway every `LOOK_MS`: an MSI that never arrives is then a line in the log rather
 * than a radio that appears to have said nothing.
 */
static bool wait_turn(void)
{
    long lines[1] = { radio.irq }, ends[2];
    unsigned count = 0, before;
    long got;
    bool ok;

    if (station.door >= 0) ends[count++] = station.door;
    if (wire.door >= 0) ends[count++] = wire.door;
    got = kosmos_irq_wait_any(lines, radio.irq >= 0 ? 1u : 0u, ticks_of_ms(LOOK_MS), ends, count);
    if (got < 0 && got != SYS_NO_INTERRUPT) {
        kosmos_sleep(ticks_of_ms(LOOK_MS));
    }
    before = radio.rx_cur;
    ok = service();
    if (radio.rx_cur != before) say_woken(got == 0);

    if (got == 0 && radio.irq >= 0) {
        (void)kosmos_irq_ack(radio.irq);
    }
    return ok;
}

/*
 * With the boot word `halts`, the firmware is stopped once, after the
 * network has been joined for a while. True when it did not stop by itself
 * within a second of being told to.
 */
static bool halted(void)
{
    static uint64_t joined_at, told_at;
    uint64_t now = kosmos_ticks();

    if (!halts || !wire.up) {
        joined_at = now;
        return false;
    }
    if (told_at != 0) {
        halts = (now - told_at) * 1000u / radio.hz < ANSWER_WAIT_MS;
        return !halts;
    }
    if ((now - joined_at) * 1000u / radio.hz > HALT_AFTER_MS && nic_lock()) {
        say(console, "iwx: stopping the firmware, as the start words ask");
        prph_write(UREG_NIC_SET_NMI_DRIVER, NMI_FROM_DRIVER);
        nic_unlock();
        told_at = now;
    }
    return false;
}

/* From the kick until there is nothing left to do but answer the chip. */
static void run(void)
{
    uint64_t start = kosmos_ticks();
    enum iwx_ctl_stage was = IWX_CTL_INIT_CFG;

    while (wait_turn()) {
        if (!radio.alive) {
            if ((kosmos_ticks() - start) * 1000u / radio.hz > ALIVE_WAIT_MS) {
                say_stop("no alive within a second of starting the firmware");
                break;
            }
            continue;
        }

        if (radio.ctl.stage != was) {
            was = radio.ctl.stage;
            if (!on_stage(was)) {
                break;
            }
            if (was == IWX_CTL_SCANNING) {
                radio.sent_at = kosmos_ticks();
            }
        }
        if (radio.moved) {
            say(console, "iwx: the network is changing channel");
            break;
        }
        if (halted()) {
            say(console, "iwx: the firmware went on");
            break;
        }

        station_serve();
        cmd_send();
        if (radio.ctl.sent && !radio.ctl.answered &&
            (kosmos_ticks() - radio.sent_at) * 1000u / radio.hz > ANSWER_WAIT_MS) {
            struct say_line line;

            say_begin(&line);
            say_text(&line, "iwx: no answer to ");
            say_text(&line, iwx_ctl_stage_name(radio.ctl.stage));
            say_text(&line, " within a second");
            say_send(console, &line);
            break;
        }
        if (was == IWX_CTL_SCANNING &&
            (kosmos_ticks() - radio.sent_at) * 1000u / radio.hz > SCAN_WAIT_MS) {
            say_stop("the scan did not complete within 15 seconds");
            break;
        }
    }
}

/*
 * The firmware has stopped: the chip is reset, which ends its writes to
 * memory, and everything known of the last firmware is forgotten. `wifid`
 * is told the radio is gone, and the network stack that the link is down.
 */
static void forget(void)
{
    if (!simulated) {
        sw_reset();
    }
    memset(&radio.ctl, 0, sizeof(radio.ctl));
    radio.rx_cur = radio.cmd_cur = 0;
    radio.alive = radio.moved = false;
    knew_network = halts = false;
    tx_reset();
    bundles_forget();

    station.announced = station.called = station.more = false;
    station.join_pending = station.leave_pending = station.keying = false;
    station.pending = 0;
    station.held_length = 0;
    station.aid = 0;
    memset(&station.keys, 0, sizeof(station.keys));
    wire_link(false);

    if (station.ring != NULL) {
        wifi_ring_publish(&station.ring->radio, WIFI_RADIO_NONE);
        if (station.pulse >= 0) {
            (void)kosmos_pulse(station.pulse, WIFI_PULSE_RADIO, 1);
        }
    }
}

/*
 * Both doors answered for `ms`, or for ever when it is 0, while there is no
 * radio. The network stack asks every second and waits for the answer, so a
 * door left alone would stop it.
 */
static void rest(unsigned ms)
{
    uint64_t start = kosmos_ticks();

    while (ms == 0 || (kosmos_ticks() - start) * 1000u / radio.hz < ms) {
        long ends[2];
        unsigned count = 0;

        if (station.door >= 0) ends[count++] = station.door;
        if (wire.door >= 0) ends[count++] = wire.door;
        if (count == 0 || kosmos_irq_wait_any(NULL, 0, ticks_of_ms(REST_LOOK_MS), ends, count)
                          < SYS_NO_INTERRUPT) {
            kosmos_sleep(ticks_of_ms(REST_LOOK_MS));
        }
        station_serve();
        /* Asked of a radio that is gone. */
        if (station.ring != NULL) {
            station.ring->down_read = wifi_ring_acquire(&station.ring->down_write);
        }
    }
}

/*
 * The radio against `iwxsim`: each command handed to it, a step of its time
 * every `LOOK_MS`, and the packets it writes read as the receive ring's
 * would be; the station's door served between. Returns if the controller fails,
 * or once when the boot word is `stops` and the network has been joined
 * for `SIM_STOP_STEPS` steps.
 */
static void simulate(void)
{
    enum iwx_ctl_stage was = IWX_CTL_INIT_CFG;
    unsigned joined_for = 0;

    iwxsim_init(&sim, facts.nvm_v4);
    iwx_ctl_start(&radio.ctl, &facts);

    for (;;) {
        station_serve();
        cmd_send();
        (void)iwxsim_step(&sim);
        rx_packets(sim_rx, iwxsim_take(&sim, sim_rx));

        if (radio.ctl.stage != was) {
            was = radio.ctl.stage;
            if (!on_stage(was)) {
                return;
            }
        }
        if (stops && wire.up && ++joined_for > SIM_STOP_STEPS) {
            stops = false;
            say(console, "iwx: the simulated firmware stopped with an error");
            return;
        }
        /* Quick until the first scan is over, then at the radio's pace. */
        if (radio.ctl.scans > 0) {
            kosmos_sleep(ticks_of_ms(LOOK_MS));
        }
    }
}

/* True when the boot word asks for the simulated radio. */
static bool simulation_asked(void)
{
    char word[16];
    long n;

    memset(word, 0, sizeof(word));
    n = kosmos_boot_option("opt/kosmos/iwx", word, sizeof(word) - 1);
    stops = strcmp(word, "stops") == 0;
    halts = strcmp(word, "halts") == 0;
    return n > 0 && (stops || strcmp(word, "simulated") == 0);
}

/*------------------------------------------------------------- the role */

/* One life of the firmware: started, and served until it stops. */
static void live(uint32_t line)
{
    if (simulated) {
        simulate();
        return;
    }
    if (!memory_fill() || !start_hw()) {
        return;
    }
    if ((rd(CSR_GP_CNTRL) & GP_CNTRL_HW_RF_KILL_SW) == 0) {
        say(console, "iwx: the radio's switch is off; starting it anyway");
    }
    if (radio.irq < 0) {
        radio.irq = kosmos_irq_claim(line);
        if (radio.irq < 0) {
            say(console, "iwx: couldn't claim its interrupt; checking every 10 "
                         "ms");
        }
    }
    if (start_fw()) {
        run();
    }
}

static bool find(struct dev_info *dev)
{
    if (kosmos_dev_find(DEV_INTEL_WIFI, 0, dev) != 0) {
        return false;
    }

    radio.regs = (uintptr_t)kosmos_dev_map(dev->base, (dev->size + PAGE - 1u) / PAGE);

    if ((long)radio.regs < 0) {
        say(console, "iwx: couldn't map the radio's registers");
        return false;
    }

    return true;
}

static void clocks(void)
{
    struct sysinfo info;

    radio.hz = 62500000u;
    radio.tick_hz = 250u;

    if (kosmos_sysinfo(&info) == 0) {
        if (info.counter_hz != 0) {
            radio.hz = info.counter_hz;
        }
        if (info.tick_hz != 0) {
            radio.tick_hz = info.tick_hz;
        }
    }
}

/*
 * **The driver**: false at once when this machine has no Intel radio, and
 * otherwise never returns once the firmware has been started. `door` and
 * `station` are the Wi-Fi station's door to it and `/Devices/wifi`, and
 * `frames` the network stack's wire, or -1 when the boot word gave the
 * station another radio.
 */
bool iwx_server(long console_cap, long door, long station_door, long frames)
{
    bool simulate_it;
    struct dev_info dev;
    const uint8_t *file;
    size_t length = 0;
    char text[32];
    struct say_line line;
    unsigned wait = REST_MIN_MS / 2u;
    int err;

    console = console_cap;
    station.door = door;
    station.pulse = station_door;
    wire.door = frames;
    radio.irq = -1;
    clocks();

    simulate_it = simulation_asked();
    if (!find(&dev)) {
        if (!simulate_it) {
            return false;
        }
        /* The T14's: an AX201 on Comet Lake's CNVi, a QuZ. */
        simulated = true;
        memset(&dev, 0, sizeof(dev));
        dev.line = 0x02F0u;
        radio.hw_rev = IWX_HW_REV_QUZ;
        say(console, "iwx: a simulated AX201 (opt/kosmos/iwx=simulated)");
    } else {
        /* `iwx_attach`: interrupts quiet, then what the chip is. */
        wr(CSR_INT_MASK, 0);
        wr(CSR_INT, ~0u);
        wr(CSR_FH_INT_STATUS, ~0u);
        radio.hw_rev_raw = rd(CSR_HW_REV);
        radio.rf_id = rd(CSR_HW_RF_ID);
        radio.hw_rev = iwx_hw_rev(radio.hw_rev_raw);
    }

    if (!iwx_device_find((uint16_t)dev.line, radio.hw_rev, radio.rf_id,
                         &radio.device)) {
        say_begin(&line);
        say_text(&line, "iwx: Intel 8086:");
        say_hex(&line, dev.line, 4);
        say_text(&line, " is not a radio this driver knows");
        say_send(console, &line);
        rest(0);
    }

    radio.pci_id = (uint16_t)dev.line;
    if (!simulated) {
        say_pci(&dev);
    }

    if (radio.device.family != IWX_FAMILY_22000) {
        say(console, radio.device.family == IWX_FAMILY_NONE
                     ? "iwx: iwx refuses this revision; not using it"
                     : "iwx: an AX210 or later, which wants the third context "
                       "info and a PNVM; not using it");
        rest(0);
    }

    file = firmware_find(radio.device.firmware, &length);

    if (file == NULL) {
        say_begin(&line);
        say_text(&line, "iwx: the image carries no ");
        say_text(&line, radio.device.firmware);
        say_send(console, &line);
        rest(0);
    }

    err = iwx_firmware_read(file, length, &firmware);

    if (err != IWX_OK) {
        say_begin(&line);
        say_text(&line, "iwx: ");
        say_text(&line, radio.device.firmware);
        say_text(&line, " is not usable, error ");
        say_dec(&line, (unsigned long)-err);
        say_send(console, &line);
        rest(0);
    }

    iwx_version_text(firmware.major, firmware.minor, firmware.api, text, sizeof(text));
    say_begin(&line);
    say_text(&line, "iwx: firmware ");
    say_text(&line, text);
    say_text(&line, ", ");
    say_dec(&line, firmware.lmac);
    say_text(&line, " LMAC, ");
    say_dec(&line, firmware.umac);
    say_text(&line, " UMAC and ");
    say_dec(&line, firmware.paging);
    say_text(&line, " paging sections");
    say_send(console, &line);

    iwx_ctl_facts(&firmware, &radio.device, &facts);

    if (!region_make(TX_PAGES, &radio.tx)) {
        say(console, "iwx: no memory the radio can reach for its management queue");
        rest(0);
    }

    if (!simulated && !memory_make()) {
        say(console, "iwx: no memory the radio can reach for its firmware and rings");
        rest(0);
    }

    /* Started again whenever it stops, sooner after a long life. */
    for (;;) {
        uint64_t began = kosmos_ticks();

        live(dev.intid);
        wait = (kosmos_ticks() - began) / radio.hz >= STEADY_S ? REST_MIN_MS : wait * 2u;
        if (wait > REST_MAX_MS) {
            wait = REST_MAX_MS;
        }
        forget();
        rest(wait);
        say(console, "iwx: starting the firmware again");
    }
}
