/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

/* Starting an RTL8111/8168 and moving frames through it (`r8169_chip.h`).
 * The names in comments are Linux's, for finding the same step there. */

#include <string.h>

#include "r8169_chip.h"

#define REG_MAC0          0x00u
#define REG_MAC4          0x04u
#define REG_MAR0          0x08u
#define REG_TX_DESC_LOW   0x20u
#define REG_TX_DESC_HIGH  0x24u
#define REG_CHIP_CMD      0x37u
#define REG_TX_POLL       0x38u
#define REG_INTR_MASK     0x3Cu
#define REG_INTR_STATUS   0x3Eu
#define REG_TX_CONFIG     0x40u
#define REG_RX_CONFIG     0x44u
#define REG_CFG9346       0x50u
#define REG_CONFIG2       0x53u
#define REG_CONFIG3       0x54u
#define REG_CONFIG5       0x56u
#define REG_PHYAR         0x60u
#define REG_PHY_STATUS    0x6Cu
#define REG_ERIDR         0x70u
#define REG_ERIAR         0x74u
#define REG_EPHYAR        0x80u
#define REG_OCPDR         0xB0u
#define REG_GPHY_OCP      0xB8u
#define REG_DLLPR         0xD0u
#define REG_MCU           0xD3u
#define REG_RX_MAX_SIZE   0xDAu
#define REG_CPLUS_CMD     0xE0u
#define REG_INTR_MITIGATE 0xE2u
#define REG_RX_DESC_LOW   0xE4u
#define REG_RX_DESC_HIGH  0xE8u
#define REG_MAX_TX_PACKET 0xECu
#define REG_MISC          0xF0u
#define REG_MISC_1        0xF2u
#define REG_IBCR0         0xF8u
#define REG_IBCR2         0xF9u
#define REG_IBISR0        0xFBu

#define CMD_RESET         0x10u
#define CMD_RX_ENABLE     0x08u
#define CMD_TX_ENABLE     0x04u
#define CMD_STOP          0x80u
#define TX_POLL_NORMAL    0x40u
#define CFG_LOCK          0x00u
#define CFG_UNLOCK        0xC0u
#define CONFIG2_CLKREQ    0x80u
#define CONFIG3_L23       0x02u
#define CONFIG5_SPI       0x08u
#define CONFIG5_ASPM      0x01u
#define DLLPR_PFM         0x40u
#define DLLPR_TX_10M_PS   0x80u
#define MISC_1_PFM_D3COLD 0x40u
#define MISC_PWM          (1u << 22)
#define MISC_RXDV_GATED   (1u << 19)
#define MCU_OOB           0x80u
#define MCU_EMPTY         0x30u     /* both FIFOs */
#define MCU_LIST_READY    0x02u
#define TXCFG_EMPTY       (1u << 11)
#define TXCFG_AUTO_FIFO   (1u << 7)
#define TXCFG_DMA_GAP     ((7u << 8) | (3u << 24))
#define RXCFG_128_INT     (1u << 15)
#define RXCFG_MULTI       (1u << 14)
#define RXCFG_EARLY_OFF   (1u << 11)
#define RXCFG_DMA         (7u << 8)
#define RXCFG_ACCEPT_ANY  0x3Fu
#define RXCFG_ACCEPT      0x0Eu     /* broadcast, multicast, this address */
#define CPLUS_KEPT        ((1u << 13) | 0x3u)
#define EARLY_SIZE        0x27u
#define FLAG              0x80000000u
#define ERI_1111          (0xFu << 12)
#define ERI_0011          (0x3u << 12)
#define ERI_0001          (0x1u << 12)

#define PHY_UP            0x02u
#define PHY_10            0x04u
#define PHY_100           0x08u
#define PHY_1000          0x10u
#define PHY_FULL          0x01u

#define INTR_WANTED       0x002Fu   /* received, sent, their errors, the link */

#define DESC_OWN          0x80000000u
#define DESC_END          0x40000000u
#define DESC_FIRST        0x20000000u
#define DESC_LAST         0x10000000u
#define RX_ERROR          (1u << 21)
#define RX_LENGTH         0x3FFFu

#define PHY_STD_BASE      0xA400u

/*-------------------------------------------------------------- registers */

static uint32_t rd(struct r8169 *c, unsigned at, unsigned bytes)
{
    return c->bus->read(c->bus->ctx, at, bytes);
}

static void wr(struct r8169 *c, unsigned at, unsigned bytes, uint32_t v)
{
    c->bus->write(c->bus->ctx, at, bytes, v);
}

static void wait_us(struct r8169 *c, unsigned us)
{
    c->bus->wait_us(c->bus->ctx, us);
}

static void change(struct r8169 *c, unsigned at, unsigned bytes,
                   uint32_t clear, uint32_t set)
{
    wr(c, at, bytes, (rd(c, at, bytes) & ~clear) | set);
}

/* Waits until the masked bits are `want`, looking `times` times. */
static bool wait_for(struct r8169 *c, unsigned at, unsigned bytes,
                     uint32_t mask, uint32_t want, unsigned us, unsigned times)
{
    while (times-- > 0) {
        if ((rd(c, at, bytes) & mask) == want) {
            return true;
        }

        wait_us(c, us);
    }

    return false;
}

static void eri_write(struct r8169 *c, unsigned at, uint32_t lanes, uint32_t v)
{
    wr(c, REG_ERIDR, 4, v);
    wr(c, REG_ERIAR, 4, FLAG | lanes | at);
    (void)wait_for(c, REG_ERIAR, 4, FLAG, 0, 100, 100);
}

static uint32_t eri_read(struct r8169 *c, unsigned at)
{
    wr(c, REG_ERIAR, 4, ERI_1111 | at);

    return wait_for(c, REG_ERIAR, 4, FLAG, FLAG, 100, 100)
           ? rd(c, REG_ERIDR, 4) : ~0u;
}

static void eri_change(struct r8169 *c, unsigned at, uint32_t clear, uint32_t set)
{
    eri_write(c, at, ERI_1111, (eri_read(c, at) & ~clear) | set);
}

static void ocp_write(struct r8169 *c, unsigned reg, uint32_t v)
{
    wr(c, REG_OCPDR, 4, FLAG | (reg << 15) | v);
}

static uint32_t ocp_read(struct r8169 *c, unsigned reg)
{
    wr(c, REG_OCPDR, 4, reg << 15);
    return rd(c, REG_OCPDR, 4) & 0xFFFFu;
}

static void ocp_change(struct r8169 *c, unsigned reg, uint32_t clear, uint32_t set)
{
    ocp_write(c, reg, (ocp_read(c, reg) & ~clear) | set);
}

struct ephy_change {
    uint16_t at, clear, set;
};

static void ephy_changes(struct r8169 *c, const struct ephy_change *e, unsigned n)
{
    for (; n > 0; n--, e++) {
        uint32_t v;

        wr(c, REG_EPHYAR, 4, (uint32_t)e->at << 16);
        v = wait_for(c, REG_EPHYAR, 4, FLAG, FLAG, 10, 100)
            ? rd(c, REG_EPHYAR, 4) & 0xFFFFu : 0xFFFFu;
        v = (v & ~(uint32_t)e->clear) | e->set;
        wr(c, REG_EPHYAR, 4, FLAG | ((uint32_t)e->at << 16) | v);
        (void)wait_for(c, REG_EPHYAR, 4, FLAG, 0, 10, 100);
        wait_us(c, 10);
    }
}

#define EPHY(c, table) ephy_changes(c, table, sizeof(table) / sizeof((table)[0]))

/*-------------------------------------------------------------------- PHY */

static bool phy_by_ocp(const struct r8169 *c)
{
    return c->kind >= R8169_G;
}

/* On the G and later a PHY register is an address: the page chosen by
 * register 31, or the standard ones at A400h. */
static unsigned phy_address(const struct r8169 *c, unsigned reg)
{
    return c->phy_page == 0 ? PHY_STD_BASE + reg * 2u
                            : (c->phy_page << 4) + (reg - 0x10u) * 2u;
}

static void phy_write(struct r8169 *c, unsigned reg, uint32_t v)
{
    if (!phy_by_ocp(c)) {
        wr(c, REG_PHYAR, 4, FLAG | (reg << 16) | (v & 0xFFFFu));
        (void)wait_for(c, REG_PHYAR, 4, FLAG, 0, 25, 20);
        wait_us(c, 20);
        return;
    }

    if (reg == 0x1Fu) {
        c->phy_page = v;
        return;
    }

    /* rtl8168g_phy_suspend_quirk: the first G needs this to wake its PHY. */
    if (c->kind == R8169_G && c->phy_page == 0 && reg == 0
        && ((v & 0x8000u) != 0 || (v & 0x0800u) == 0)) {
        eri_change(c, 0x1A8, 0, 0xFC000000u);
    }

    wr(c, REG_GPHY_OCP, 4, FLAG | (phy_address(c, reg) << 15) | (v & 0xFFFFu));
    (void)wait_for(c, REG_GPHY_OCP, 4, FLAG, 0, 25, 10);
}

static uint32_t phy_read(struct r8169 *c, unsigned reg)
{
    uint32_t v;

    if (!phy_by_ocp(c)) {
        wr(c, REG_PHYAR, 4, reg << 16);
        v = wait_for(c, REG_PHYAR, 4, FLAG, FLAG, 25, 20)
            ? rd(c, REG_PHYAR, 4) & 0xFFFFu : 0xFFFFu;
        wait_us(c, 20);
        return v;
    }

    wr(c, REG_GPHY_OCP, 4, phy_address(c, reg) << 15);

    return wait_for(c, REG_GPHY_OCP, 4, FLAG, FLAG, 25, 10)
           ? rd(c, REG_GPHY_OCP, 4) & 0xFFFFu : 0xFFFFu;
}

static void phy_change(struct r8169 *c, unsigned page, unsigned reg,
                       uint32_t clear, uint32_t set)
{
    phy_write(c, 0x1F, page);
    phy_write(c, reg, (phy_read(c, reg) & ~clear) | set);
    phy_write(c, 0x1F, 0);
}

/* A parameter of the PHY's: its number in one register, its value in the
 * next. The pair is on another page before the G. */
static void phy_param(struct r8169 *c, unsigned number, uint32_t clear, uint32_t set)
{
    unsigned select = phy_by_ocp(c) ? 0x13u : 0x05u;

    phy_write(c, 0x1F, phy_by_ocp(c) ? 0x0A43u : 0x0005u);
    phy_write(c, select, number);
    phy_write(c, select + 1u, (phy_read(c, select + 1u) & ~clear) | set);
    phy_write(c, 0x1F, 0);
}

/* r8168d_modify_extpage. */
static void phy_extended(struct r8169 *c, unsigned page, unsigned reg,
                         uint32_t clear, uint32_t set)
{
    phy_write(c, 0x1F, 0x0007);
    phy_write(c, 0x1E, page);
    phy_write(c, reg, (phy_read(c, reg) & ~clear) | set);
    phy_write(c, 0x1F, 0);
}

static void phy_setup_f(struct r8169 *c)
{
    if (c->kind == R8169_E_VL) {
        phy_extended(c, 0xAC, 0x18, 0xFFFF, 0x0006);
        phy_change(c, 0x0003, 0x09, 0xFFFF, 0xA20F);
        phy_param(c, 0x8B5B, 0xFFFF, 0x9222);
        phy_param(c, 0x8B6D, 0xFFFF, 0x8000);
        phy_param(c, 0x8B76, 0xFFFF, 0x8000);
        phy_write(c, 0x1F, 0x0005);
        phy_write(c, 0x05, 0x8B80);
        phy_write(c, 0x17, phy_read(c, 0x17) | 0x0006u);
        phy_write(c, 0x1F, 0);
    } else if (c->kind == R8169_F_1) {
        phy_change(c, 0x0003, 0x09, 0xFFFF, 0xA20F);
        phy_param(c, 0x8B55, 0xFFFF, 0);
        phy_param(c, 0x8B5E, 0xFFFF, 0);
        phy_param(c, 0x8B67, 0xFFFF, 0);
        phy_param(c, 0x8B70, 0xFFFF, 0);
        phy_extended(c, 0x78, 0x17, 0xFFFF, 0);
        phy_extended(c, 0x78, 0x19, 0xFFFF, 0x00FB);
        phy_param(c, 0x8B79, 0xFFFF, 0xAA00);
        phy_change(c, 0x0003, 0x01, 0xFFFF, 0x328A);
    }

    if (c->kind != R8169_E_VL) {
        phy_param(c, 0x8B80, 0, 0x0006);
    }

    phy_extended(c, 0x2D, 0x18, 0, 0x0010);
    phy_change(c, 0, 0x14, 0, 0x8000);
    phy_param(c, 0x8B86, 0, 0x0001);

    if (c->kind != R8169_F_2) {
        phy_param(c, 0x8B85, 0, 0x4000);
    }

    phy_extended(c, 0x20, 0x15, 0, 0x0100);
    phy_param(c, 0x8B85, 0, 0x2000);

    if (c->kind == R8169_E_VL) {
        phy_change(c, 0x0003, 0x19, 0, 0x0001);
        phy_change(c, 0x0003, 0x10, 0, 0x0400);
        phy_change(c, 0x0005, 0x01, 0, 0x0100);
    }
}

/* The regulator's mode, a value written to the PHY step by step. */
static void phy_regulator(struct r8169 *c, unsigned reg, uint32_t v)
{
    phy_write(c, 0x1F, 0x0BCD);
    phy_write(c, 0x14, 0x5065);
    phy_write(c, 0x14, 0xD065);
    phy_write(c, 0x1F, 0x0BC8);
    phy_write(c, reg, v);
    phy_write(c, 0x1F, 0x0BCD);
    phy_write(c, 0x14, 0x1065);
    phy_write(c, 0x14, 0x9065);
    phy_write(c, 0x14, 0x1065);
    phy_write(c, 0x1F, 0);
}

static void phy_adjust_10m(struct r8169 *c)
{
    phy_change(c, 0x0BCC, 0x14, 0x0100, 0);
    phy_change(c, 0x0A44, 0x11, 0, 0x00C0);
    phy_param(c, 0x8084, 0x6000, 0);
    phy_change(c, 0x0A43, 0x10, 0, 0x1003);
}

static void phy_setup_g(struct r8169 *c)
{
    uint32_t v;

    phy_write(c, 0x1F, 0x0A46);
    v = phy_read(c, 0x10);
    phy_change(c, 0x0BCC, 0x12, 0x8000, (v & 0x100u) != 0 ? 0 : 0x8000);
    phy_write(c, 0x1F, 0x0A46);
    v = phy_read(c, 0x13);
    phy_change(c, 0x0C41, 0x15, 0x0002, (v & 0x100u) != 0 ? 0x0002 : 0);
    phy_change(c, 0x0A44, 0x11, 0, 0x000C);
    phy_adjust_10m(c);
    phy_change(c, 0x0A4B, 0x11, 0, 0x0004);
    phy_param(c, 0x8012, 0, 0x8000);
    phy_change(c, 0x0C42, 0x11, 0x2000, 0x4000);
    phy_regulator(c, 0x11, 0x5655);
}

static void phy_setup_ep(struct r8169 *c)
{
    static const uint16_t estimation[][2] = {
        { 0x80F3, 0x8B00 }, { 0x80F0, 0x3A00 }, { 0x80EF, 0x0500 },
        { 0x80F6, 0x6E00 }, { 0x80EC, 0x6800 }, { 0x80ED, 0x7C00 },
        { 0x80F2, 0xF400 }, { 0x80F4, 0x8500 }, { 0x8110, 0xA800 },
        { 0x810F, 0x1D00 }, { 0x8111, 0xF500 }, { 0x8113, 0x6100 },
        { 0x8115, 0x9200 }, { 0x810E, 0x0400 }, { 0x810C, 0x7C00 },
        { 0x810B, 0x5A00 }, { 0x80D1, 0xFF00 }, { 0x80CD, 0x9E00 },
        { 0x80D3, 0x0E00 }, { 0x80D5, 0xCA00 }, { 0x80D7, 0x8400 },
    };
    unsigned i;

    phy_adjust_10m(c);
    phy_param(c, 0x8012, 0, 0x8000);
    phy_change(c, 0x0C42, 0x11, 0x2000, 0x4000);

    for (i = 0; i < sizeof(estimation) / sizeof(estimation[0]); i++) {
        phy_param(c, estimation[i][0], 0xFF00, estimation[i][1]);
    }

    phy_regulator(c, 0x12, 0x00ED);
}

static void phy_setup_h(struct r8169 *c)
{
    uint32_t low, high, v;

    phy_param(c, 0x808A, 0x003F, 0x000A);
    phy_param(c, 0x0811, 0, 0x0800);
    phy_change(c, 0x0A42, 0x16, 0, 0x0002);
    phy_change(c, 0x0A44, 0x11, 0, 0x0800);

    /* rtl8168h_2_get_adc_bias_ioffset. */
    ocp_write(c, 0xDD02, 0x807D);
    high = ocp_read(c, 0xDD02);
    low = ocp_read(c, 0xDD00);
    v = ((low >> 1) & 0x7FF8u) | (low & 0x7u) | ((high & 0x80u) != 0 ? 0x8000u : 0);

    if (v != 0xFFFFu) {
        phy_change(c, 0x0BCF, 0x16, 0xFFFF, v);
    }

    phy_write(c, 0x1F, 0x0BCD);
    v = phy_read(c, 0x16) & 0xFu;
    v = v > 3u ? v - 3u : 0;
    phy_change(c, 0x0BCD, 0x17, 0xFFFF, v * 0x1111u);
    phy_change(c, 0x0A44, 0x11, 0x0080, 0);
    phy_change(c, 0x0A43, 0x10, 0x0001, 0);
}

/* The PHY woken, set up for its chip, and told to agree a speed with the
 * far end: every one up to a gigabit, full duplex at that. */
static void phy_start(struct r8169 *c)
{
    unsigned i;

    c->phy_page = 0;
    phy_write(c, 0x1F, 0);
    phy_write(c, 0x00, phy_read(c, 0x00) & ~0x0800u);
    wait_us(c, 20000);

    switch (c->kind) {
    case R8169_G:  phy_setup_g(c);  break;
    case R8169_EP: phy_setup_ep(c); break;
    case R8169_H:  phy_setup_h(c);  break;
    case R8169_GU:                  break;
    default:       phy_setup_f(c);  break;
    }

    if (phy_by_ocp(c)) {
        if (c->kind != R8169_GU) {
            phy_change(c, 0x0A43, 0x10, 0x0004, 0);
        }

        phy_change(c, 0x0A43, 0x11, 0, 0x0010);
    }

    phy_write(c, 0x00, phy_read(c, 0x00) | 0x8000u);

    for (i = 0; i < 60u && (phy_read(c, 0x00) & 0x8000u) != 0; i++) {
        wait_us(c, 10000);
    }

    phy_write(c, 0x04, 0x0DE1);
    phy_write(c, 0x09, 0x0200);
    phy_write(c, 0x00, 0x1200);
}

/*-------------------------------------------------------------- the chips */

static const struct {
    unsigned        mask, xid;
    enum r8169_kind kind;
    const char     *name;
} chips[] = {
    { 0x7CF, 0x502, R8169_EP,   "RTL8168ep" },
    { 0x7CF, 0x541, R8169_H,    "RTL8168h" },
    { 0x7CF, 0x6C0, R8169_H,    "RTL8168M" },
    { 0x7CF, 0x509, R8169_GU,   "RTL8168gu" },
    { 0x7CF, 0x4C0, R8169_G,    "RTL8168g" },
    { 0x7CF, 0x481, R8169_F_2,  "RTL8168f" },
    { 0x7CF, 0x480, R8169_F_1,  "RTL8168f" },
    { 0x7C8, 0x2C8, R8169_E_VL, "RTL8168evl" },
};

enum r8169_kind r8169_kind_of(unsigned xid, const char **name)
{
    unsigned i;

    for (i = 0; i < sizeof(chips) / sizeof(chips[0]); i++) {
        if ((xid & chips[i].mask) == chips[i].xid) {
            if (name != NULL) {
                *name = chips[i].name;
            }

            return chips[i].kind;
        }
    }

    return R8169_UNKNOWN;
}

bool r8169_identify(struct r8169 *c)
{
    c->xid = (rd(c, REG_TX_CONFIG, 4) >> 20) & 0xFCFu;
    c->kind = r8169_kind_of(c->xid, NULL);
    return c->kind != R8169_UNKNOWN;
}

static void fifo_sizes(struct r8169 *c, unsigned receive)
{
    eri_write(c, 0xC8, ERI_1111, (receive << 16) | 0x02u);
    eri_write(c, 0xE8, ERI_1111, (0x10u << 16) | 0x06u);
}

static void packet_filter_reset(struct r8169 *c)
{
    eri_change(c, 0xDC, 1u, 0);
    eri_change(c, 0xDC, 0, 1u);
}

/* rtl_hw_start_8168e_2 and rtl_hw_start_8168f_1. */
static void setup_f(struct r8169 *c)
{
    static const struct ephy_change evl[] = {
        { 0x09, 0, 0x0080 }, { 0x19, 0, 0x0224 }, { 0x00, 0, 0x0004 },
        { 0x0C, 0x3DF0, 0x0200 },
    };
    static const struct ephy_change f[] = {
        { 0x06, 0x00C0, 0x0020 }, { 0x08, 0x0001, 0x0002 }, { 0x09, 0, 0x0080 },
        { 0x19, 0, 0x0224 }, { 0x00, 0, 0x0008 }, { 0x0C, 0x3DF0, 0x0200 },
    };
    bool is_evl = c->kind == R8169_E_VL;

    if (is_evl) {
        EPHY(c, evl);
    }

    eri_write(c, 0xC0, ERI_0011, 0);
    eri_write(c, 0xB8, ERI_1111, 0);
    fifo_sizes(c, 0x10);
    packet_filter_reset(c);
    eri_change(c, 0x1B0, 0, 0x10);
    eri_change(c, 0x1D0, 0, is_evl ? 0x02 : 0x12);
    eri_write(c, 0xCC, ERI_1111, 0x50);
    eri_write(c, 0xD0, ERI_1111, is_evl ? 0x07FF0060u : 0x60u);

    change(c, REG_MCU, 1, MCU_OOB, 0);
    change(c, REG_DLLPR, 1, 0, DLLPR_PFM);
    change(c, REG_MISC, 4, 0, MISC_PWM);
    change(c, REG_CONFIG5, 1, CONFIG5_SPI, 0);

    if (!is_evl) {
        EPHY(c, f);
    }
}

/* What the G and every later one share: the frames let in, and the FIFO
 * and pause thresholds. */
static void setup_common_g(struct r8169 *c, unsigned pause_low, unsigned pause_high)
{
    fifo_sizes(c, 0x08);
    eri_write(c, 0xCC, ERI_0001, pause_low);
    eri_write(c, 0xD0, ERI_0001, pause_high);
    packet_filter_reset(c);
    change(c, REG_MISC, 4, MISC_RXDV_GATED, 0);
    eri_write(c, 0xC0, ERI_0011, 0);
    eri_write(c, 0xB8, ERI_0011, 0);
    change(c, REG_CONFIG3, 1, CONFIG3_L23, 0);
}

/* rtl_hw_start_8168g_1 and _2. */
static void setup_g(struct r8169 *c)
{
    static const struct ephy_change g[] = {
        { 0x00, 0x0008, 0 }, { 0x0C, 0x3FF0, 0x0820 }, { 0x1E, 0, 0x0001 },
        { 0x19, 0x8000, 0 },
    };
    static const struct ephy_change gu[] = {
        { 0x00, 0x0008, 0 }, { 0x0C, 0x3FF0, 0x0820 }, { 0x19, 0xFFFF, 0x7C00 },
        { 0x1E, 0xFFFF, 0x20EB }, { 0x0D, 0xFFFF, 0x1666 }, { 0x00, 0xFFFF, 0x10A3 },
        { 0x06, 0xFFFF, 0xF050 }, { 0x04, 0, 0x0010 }, { 0x1D, 0x4000, 0 },
    };

    setup_common_g(c, 0x38, 0x48);
    eri_write(c, 0x2F8, ERI_0011, 0x1D8F);
    eri_change(c, 0x2FC, 0x06, 0x01);
    eri_change(c, 0x1B0, 0x1000, 0);

    if (c->kind == R8169_G) {
        EPHY(c, g);
    } else {
        EPHY(c, gu);
    }
}

/* rtl_hw_start_8168h_1. */
static void setup_h(struct r8169 *c)
{
    static const struct ephy_change h[] = {
        { 0x1E, 0x0800, 0x0001 }, { 0x1D, 0, 0x0800 }, { 0x05, 0xFFFF, 0x2089 },
        { 0x06, 0xFFFF, 0x5881 }, { 0x04, 0xFFFF, 0x854A }, { 0x01, 0xFFFF, 0x068B },
    };
    uint32_t count;

    EPHY(c, h);
    setup_common_g(c, 0x38, 0x48);
    eri_change(c, 0xDC, 0, 0x1C);
    eri_write(c, 0x5F0, ERI_0011, 0x4F87);
    change(c, REG_DLLPR, 1, DLLPR_PFM | DLLPR_TX_10M_PS, 0);
    change(c, REG_MISC_1, 1, MISC_1_PFM_D3COLD, 0);
    eri_change(c, 0x1B0, 0x1000, 0);

    phy_write(c, 0x1F, 0x0C42);
    count = phy_read(c, 0x13) & 0x3FFFu;
    phy_write(c, 0x1F, 0);

    if (count > 0) {
        ocp_change(c, 0xD412, 0x0FFF, (16000000u / count) & 0x0FFFu);
    }

    ocp_change(c, 0xE056, 0x00F0, 0);
    ocp_change(c, 0xE052, 0x6000, 0x8008);
    ocp_change(c, 0xE0D6, 0x01FF, 0x017F);
    ocp_change(c, 0xD420, 0x0FFF, 0x047F);
    ocp_write(c, 0xE63E, 1);
    ocp_write(c, 0xE63E, 0);
    ocp_write(c, 0xC094, 0);
    ocp_write(c, 0xC09E, 0);
}

/* rtl8168ep_stop_cmac: the management controller lets go of the wire. */
static void ep_stop_management(struct r8169 *c)
{
    change(c, REG_IBCR2, 1, 0x01, 0);
    (void)wait_for(c, REG_IBISR0, 1, 0x20, 0x20, 10000, 100);
    change(c, REG_IBISR0, 1, 0, 0x20);
    change(c, REG_IBCR0, 1, 0x01, 0);
}

/* rtl_hw_start_8168ep_3. */
static void setup_ep(struct r8169 *c)
{
    static const struct ephy_change ep[] = {
        { 0x00, 0, 0x0080 }, { 0x0D, 0x0100, 0x0200 }, { 0x19, 0x8021, 0 },
        { 0x1E, 0, 0x2000 },
    };

    EPHY(c, ep);
    ep_stop_management(c);
    setup_common_g(c, 0x2F, 0x5F);
    eri_write(c, 0x5F0, ERI_0011, 0x4F87);
    eri_change(c, 0x2FC, 0x06, 0x01);
    change(c, REG_DLLPR, 1, DLLPR_PFM | DLLPR_TX_10M_PS, 0);
    change(c, REG_MISC_1, 1, MISC_1_PFM_D3COLD, 0);
    ocp_change(c, 0xD3E2, 0x0FFF, 0x0271);
    ocp_change(c, 0xD3E4, 0x00FF, 0);
    ocp_change(c, 0xE860, 0, 0x0080);
}

/*-------------------------------------------------------------- the rings */

static uint32_t get32(const uint8_t *p)
{
    return *(const volatile uint32_t *)(const void *)p;
}

static void put32(uint8_t *p, uint32_t v)
{
    *(volatile uint32_t *)(void *)p = v;
}

static uint8_t *rx_desc(struct r8169 *c, unsigned i)
{
    return c->mem + R8169_RX_DESC_AT + i * R8169_DESC_BYTES;
}

static uint8_t *tx_desc(struct r8169 *c, unsigned i)
{
    return c->mem + R8169_TX_DESC_AT + i * R8169_DESC_BYTES;
}

/* A receive descriptor given to the chip: its owner bit written last. */
static void rx_give(struct r8169 *c, unsigned i)
{
    uint64_t at = c->phys + R8169_RX_FRAMES_AT + i * R8169_FRAME_SLOT;
    uint8_t *d = rx_desc(c, i);

    put32(d + 4, 0);
    put32(d + 8, (uint32_t)at);
    put32(d + 12, (uint32_t)(at >> 32));
    c->bus->barrier();
    put32(d, DESC_OWN | R8169_FRAME_SLOT
             | (i == R8169_RX_SLOTS - 1u ? DESC_END : 0u));
}

static void rings_reset(struct r8169 *c)
{
    unsigned i;

    memset(c->mem, 0, R8169_RX_FRAMES_AT);

    for (i = 0; i < R8169_RX_SLOTS; i++) {
        rx_give(c, i);
    }

    put32(tx_desc(c, R8169_TX_SLOTS - 1u), DESC_END);
    c->rx_next = c->tx_next = c->tx_clean = c->tx_used = 0;
    c->bus->barrier();
}

/*--------------------------------------------------------------- starting */

static bool mac_usable(const uint8_t *mac)
{
    static const uint8_t none[6];

    return (mac[0] & 1u) == 0 && memcmp(mac, none, 6) != 0;
}

static void mac_from(uint8_t *mac, uint32_t low, uint32_t high)
{
    unsigned i;

    for (i = 0; i < 6u; i++) {
        mac[i] = (uint8_t)(i < 4u ? low >> (i * 8u) : high >> ((i - 4u) * 8u));
    }
}

static bool read_mac(struct r8169 *c)
{
    if (c->kind != R8169_E_VL) {
        uint32_t low = eri_read(c, 0xE0);

        mac_from(c->mac, low, eri_read(c, 0xE4));

        if (mac_usable(c->mac)) {
            return true;
        }
    }

    mac_from(c->mac, rd(c, REG_MAC0, 4), rd(c, REG_MAC4, 4));
    return mac_usable(c->mac);
}

static void mac_set(struct r8169 *c)
{
    const uint8_t *m = c->mac;

    wr(c, REG_MAC4, 4, (uint32_t)m[4] | (uint32_t)m[5] << 8);
    (void)rd(c, REG_MAC4, 4);
    wr(c, REG_MAC0, 4, (uint32_t)m[0] | (uint32_t)m[1] << 8
                       | (uint32_t)m[2] << 16 | (uint32_t)m[3] << 24);
    (void)rd(c, REG_MAC0, 4);
}

/* rtl_hw_init_8168g: taken from the firmware, its receive path shut. */
static void take_over(struct r8169 *c)
{
    if (c->kind < R8169_G) {
        return;
    }

    if (c->kind == R8169_EP) {
        ep_stop_management(c);
    }

    change(c, REG_MISC, 4, 0, MISC_RXDV_GATED);
    wait_us(c, 2000);
    (void)wait_for(c, REG_TX_CONFIG, 4, TXCFG_EMPTY, TXCFG_EMPTY, 100, 42);
    (void)wait_for(c, REG_MCU, 1, MCU_EMPTY, MCU_EMPTY, 100, 42);
    change(c, REG_CHIP_CMD, 1, CMD_TX_ENABLE | CMD_RX_ENABLE, 0);
    wait_us(c, 1000);
    change(c, REG_MCU, 1, MCU_OOB, 0);
    ocp_change(c, 0xE8DE, 0x4000, 0);
    (void)wait_for(c, REG_MCU, 1, MCU_LIST_READY, MCU_LIST_READY, 100, 42);
    ocp_change(c, 0xE8DE, 0, 0x8000);
    (void)wait_for(c, REG_MCU, 1, MCU_LIST_READY, MCU_LIST_READY, 100, 42);
}

/* rtl8169_cleanup: quiet, then reset. */
static bool quiet_and_reset(struct r8169 *c)
{
    wr(c, REG_INTR_MASK, 2, 0);
    wr(c, REG_INTR_STATUS, 2, 0xFFFF);
    change(c, REG_RX_CONFIG, 4, RXCFG_ACCEPT_ANY, 0);

    if (c->kind < R8169_G) {
        change(c, REG_CHIP_CMD, 1, 0, CMD_STOP);
        (void)wait_for(c, REG_TX_CONFIG, 4, TXCFG_EMPTY, TXCFG_EMPTY, 100, 666);
    } else {
        change(c, REG_MISC, 4, 0, MISC_RXDV_GATED);
        wait_us(c, 4000);
    }

    wr(c, REG_CHIP_CMD, 1, CMD_RESET);
    return wait_for(c, REG_CHIP_CMD, 1, CMD_RESET, 0, 100, 100);
}

/* The PCI Express power saving off: a link asleep adds delay to every frame. */
static void power_saving_off(struct r8169 *c)
{
    if (c->kind == R8169_H) {
        ocp_change(c, 0xE092, 0x00FF, 0);
    }

    change(c, REG_CONFIG2, 1, CONFIG2_CLKREQ, 0);
    change(c, REG_CONFIG5, 1, CONFIG5_ASPM, 0);
}

/* rtl_hw_start. The configuration registers are locked but for this. */
static void hardware_start(struct r8169 *c)
{
    uint32_t receive = RXCFG_128_INT | RXCFG_MULTI | RXCFG_DMA
                       | (c->kind >= R8169_G ? RXCFG_EARLY_OFF : 0u);
    uint64_t rx = c->phys + R8169_RX_DESC_AT, tx = c->phys + R8169_TX_DESC_AT;

    wr(c, REG_CFG9346, 1, CFG_UNLOCK);
    mac_set(c);
    power_saving_off(c);
    wr(c, REG_CPLUS_CMD, 2, rd(c, REG_CPLUS_CMD, 2) & CPLUS_KEPT);
    wr(c, REG_MAX_TX_PACKET, 1, EARLY_SIZE);

    switch (c->kind) {
    case R8169_G:
    case R8169_GU: setup_g(c);  break;
    case R8169_H:  setup_h(c);  break;
    case R8169_EP: setup_ep(c); break;
    default:       setup_f(c);  break;
    }

    wr(c, REG_INTR_MITIGATE, 2, 0);

    if (c->kind >= R8169_G) {
        ocp_change(c, 0xC0AC, 0, 0x1F80);
    } else {
        eri_change(c, 0xD4, 0, 0x1F00);
    }

    wr(c, REG_RX_MAX_SIZE, 2, R8169_FRAME_SLOT);
    wr(c, REG_TX_DESC_HIGH, 4, (uint32_t)(tx >> 32));
    wr(c, REG_TX_DESC_LOW, 4, (uint32_t)tx);
    wr(c, REG_RX_DESC_HIGH, 4, (uint32_t)(rx >> 32));
    wr(c, REG_RX_DESC_LOW, 4, (uint32_t)rx);
    wr(c, REG_CFG9346, 1, CFG_LOCK);
    (void)rd(c, REG_CHIP_CMD, 1);

    wr(c, REG_CHIP_CMD, 1, CMD_TX_ENABLE | CMD_RX_ENABLE);
    wr(c, REG_RX_CONFIG, 4, receive);
    wr(c, REG_TX_CONFIG, 4, TXCFG_DMA_GAP | TXCFG_AUTO_FIFO);

    /* Every multicast frame let in: the stack keeps those it joined. */
    wr(c, REG_MAR0 + 4u, 4, 0xFFFFFFFFu);
    wr(c, REG_MAR0, 4, 0xFFFFFFFFu);
    wr(c, REG_RX_CONFIG, 4, receive | RXCFG_ACCEPT);
}

/* rtl_link_chg_patch, for the two generations that need it. */
static void link_changed(struct r8169 *c)
{
    struct r8169_link now;

    if (c->kind >= R8169_G) {
        return;
    }

    r8169_link(c, &now);

    if (!now.up) {
        return;
    }

    eri_write(c, 0x1BC, ERI_1111, now.mbps == 1000u ? 0x11u : 0x1Fu);
    eri_write(c, 0x1DC, ERI_1111,
              now.mbps == 1000u || (now.mbps == 100u && c->kind == R8169_E_VL)
              ? 0x05u : 0x3Fu);

    if (c->kind == R8169_E_VL) {
        packet_filter_reset(c);
    }
}

bool r8169_quiet(struct r8169 *c)
{
    return quiet_and_reset(c);
}

bool r8169_start(struct r8169 *c)
{
    take_over(c);

    if (!quiet_and_reset(c) || !read_mac(c)) {
        return false;
    }

    phy_start(c);
    rings_reset(c);
    hardware_start(c);
    link_changed(c);
    return true;
}

/*----------------------------------------------------------------- running */

unsigned r8169_events(struct r8169 *c)
{
    unsigned events;

    wr(c, REG_INTR_MASK, 2, 0);
    events = rd(c, REG_INTR_STATUS, 2);
    wr(c, REG_INTR_STATUS, 2, events);

    if ((events & 0x20u) != 0) {
        link_changed(c);
    }

    return events;
}

void r8169_listen(struct r8169 *c)
{
    wr(c, REG_INTR_MASK, 2, INTR_WANTED);
}

void r8169_reclaim(struct r8169 *c)
{
    bool freed = false;

    while (c->tx_used > 0 && (get32(tx_desc(c, c->tx_clean)) & DESC_OWN) == 0) {
        c->tx_clean = (c->tx_clean + 1u) % R8169_TX_SLOTS;
        c->tx_used--;
        c->sent++;
        freed = true;
    }

    /* The chip loses a request to send that comes too close to another. */
    if (freed && c->tx_used > 0) {
        wr(c, REG_TX_POLL, 1, TX_POLL_NORMAL);
    }
}

bool r8169_send(struct r8169 *c, const uint8_t *frame, unsigned length)
{
    unsigned i = c->tx_next, on_wire = length;
    uint64_t at = c->phys + R8169_TX_FRAMES_AT + i * R8169_FRAME_SLOT;
    uint8_t *slot = c->mem + R8169_TX_FRAMES_AT + i * R8169_FRAME_SLOT;
    uint8_t *d = tx_desc(c, i);

    if (length < 14u || length > 1518u) {
        return false;
    }

    r8169_reclaim(c);

    if (c->tx_used == R8169_TX_SLOTS) {
        c->refused++;
        return false;
    }

    memcpy(slot, frame, length);

    /* The evl does not pad a short frame. */
    if (length < 60u) {
        memset(slot + length, 0, 60u - length);
        on_wire = 60u;
    }

    put32(d + 4, 0);
    put32(d + 8, (uint32_t)at);
    put32(d + 12, (uint32_t)(at >> 32));
    c->bus->barrier();
    put32(d, DESC_OWN | DESC_FIRST | DESC_LAST | on_wire
             | (i == R8169_TX_SLOTS - 1u ? DESC_END : 0u));
    c->bus->barrier();

    c->tx_next = (i + 1u) % R8169_TX_SLOTS;
    c->tx_used++;
    wr(c, REG_TX_POLL, 1, TX_POLL_NORMAL);
    return true;
}

unsigned r8169_receive(struct r8169 *c,
                       void (*take)(void *ctx, const uint8_t *frame, unsigned length),
                       void *ctx)
{
    unsigned taken = 0, looked;

    for (looked = 0; looked < R8169_RX_SLOTS; looked++) {
        uint32_t status = get32(rx_desc(c, c->rx_next));
        unsigned length = status & RX_LENGTH;

        if ((status & DESC_OWN) != 0) {
            break;
        }

        c->bus->barrier();

        /* The four bytes of checksum at the end are the chip's to check. */
        if ((status & RX_ERROR) == 0
            && (status & (DESC_FIRST | DESC_LAST)) == (DESC_FIRST | DESC_LAST)
            && length >= 18u && length <= R8169_FRAME_SLOT) {
            take(ctx, c->mem + R8169_RX_FRAMES_AT + c->rx_next * R8169_FRAME_SLOT,
                 length - 4u);
            c->received++;
            taken++;
        } else {
            c->errors++;
        }

        rx_give(c, c->rx_next);
        c->rx_next = (c->rx_next + 1u) % R8169_RX_SLOTS;
    }

    return taken;
}

void r8169_link(struct r8169 *c, struct r8169_link *out)
{
    uint32_t s = rd(c, REG_PHY_STATUS, 1);

    out->up = (s & PHY_UP) != 0;
    out->mbps = !out->up ? 0 : (s & PHY_1000) != 0 ? 1000u
              : (s & PHY_100) != 0 ? 100u : (s & PHY_10) != 0 ? 10u : 0;
    /* A gigabit is always full duplex here: only that is offered. */
    out->full_duplex = out->up && ((s & PHY_FULL) != 0 || out->mbps == 1000u);
}
