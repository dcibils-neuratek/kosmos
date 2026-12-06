/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * An RTL8188EU brought up and driven over `struct rtl_bus`. `rtl8xxxu.h`
 * says what and why; every function below names Linux's it follows, in
 * `drivers/net/wireless/realtek/rtl8xxxu/core.c` unless it says `8188e.c`
 * or `8188f.c` (master 2f77c666, as `rtl8xxxu_decode.h` cites it).
 *
 * The register names and bits are `regs.h`'s; only those this file uses
 * are here, each with Linux's name.
 */

#include <string.h>

#include "rtl8xxxu.h"

#include "../../include/bytes.h"

/*------------------------------------------------------------ registers */

#define REG_SYS_ISO_CTRL            0x0000
#define REG_SYS_FUNC                0x0002
#define REG_APS_FSMCO               0x0004
#define REG_SYS_CLKR                0x0008
#define REG_9346CR                  0x000A
#define REG_RSV_CTRL                0x001C
#define REG_RF_CTRL                 0x001F
#define REG_LPLDO_CTRL              0x0023
#define REG_AFE_XTAL_CTRL           0x0024
#define REG_EFUSE_CTRL              0x0030
#define REG_GPIO_MUXCFG             0x0040
#define REG_GPIO_IO_SEL             0x0042
#define REG_GPIO_PIN_CTRL           0x0044
#define REG_LEDCFG2                 0x004E
#define REG_PAD_CTRL1               0x0064
#define REG_MCU_FW_DL               0x0080
#define REG_HIMR0                   0x00B0
#define REG_HISR0                   0x00B4
#define REG_HIMR1                   0x00B8
#define REG_EFUSE_ACCESS            0x00CF
#define REG_SYS_CFG                 0x00F0
#define REG_CR                      0x0100
#define REG_MSR                     0x0102
#define REG_PBP                     0x0104
#define REG_TRXDMA_CTRL             0x010C
#define REG_TRXFF_BNDY              0x0114
#define REG_32K_CTRL                0x0194
#define REG_HMTFR                   0x01CC
#define REG_HMBOX_0                 0x01D0
#define REG_LLT_INIT                0x01E0
#define REG_HMBOX_EXT0_8723B        0x01F0
#define REG_RQPN                    0x0200
#define REG_TDECTRL                 0x0208
#define REG_TXDMA_OFFSET_CHK        0x020C
#define REG_RQPN_NPQ                0x0214
#define REG_FWHW_TXQ_CTRL           0x0420
#define REG_HWSEQ_CTRL              0x0423
#define REG_TXPKTBUF_BCNQ_BDNY      0x0424
#define REG_TXPKTBUF_MGQ_BDNY       0x0425
#define REG_SPEC_SIFS               0x0428
#define REG_RETRY_LIMIT             0x042A
#define REG_DARFRC                  0x0430
#define REG_RARFRC                  0x0438
#define REG_RESPONSE_RATE_SET       0x0440
#define REG_TXPKTBUF_WMAC_LBK_BF_HD 0x045D
#define REG_PKT_VO_VI_LIFE_TIME     0x04C0
#define REG_PKT_BE_BK_LIFE_TIME     0x04C2
#define REG_MAX_AGGR_NUM            0x04CA
#define REG_BAR_MODE_CTRL           0x04CC
#define REG_EARLY_MODE_CONTROL_8188E 0x04D0
#define REG_TX_REPORT_CTRL          0x04EC
#define REG_TX_REPORT_TIME          0x04F0
#define REG_EDCA_VO_PARAM           0x0500
#define REG_EDCA_VI_PARAM           0x0504
#define REG_EDCA_BE_PARAM           0x0508
#define REG_EDCA_BK_PARAM           0x050C
#define REG_BEACON_TCFG             0x0510
#define REG_SIFS_CCK                0x0514
#define REG_SIFS_OFDM               0x0516
#define REG_TXPAUSE                 0x0522
#define REG_TBTT_PROHIBIT           0x0540
#define REG_BEACON_CTRL             0x0550
#define REG_DUAL_TSF_RST            0x0553
#define REG_DRIVER_EARLY_INT        0x0558
#define REG_BEACON_DMA_TIME         0x0559
#define REG_BCN_MAX_ERR             0x055D
#define REG_SCH_TX_CMD              0x05F8
#define REG_BW_OPMODE               0x0603
#define REG_RCR                     0x0608
#define REG_RX_DRVINFO_SZ           0x060F
#define REG_MACID                   0x0610
#define REG_BSSID                   0x0618
#define REG_MAR                     0x0620
#define REG_MAC_SPEC_SIFS           0x063A
#define REG_ACKTO                   0x0640
#define REG_NAV_UPPER               0x0652
#define REG_CAM_CMD                 0x0670
#define REG_CAM_WRITE               0x0674
#define REG_SECURITY_CFG            0x0680
#define REG_RXFLTMAP0               0x06A0
#define REG_RXFLTMAP2               0x06A4
#define REG_BCN_PSR_RPT             0x06A8
#define REG_FPGA0_RF_MODE           0x0800
#define REG_FPGA0_XA_HSSI_PARM1     0x0820
#define REG_FPGA0_XA_HSSI_PARM2     0x0824
#define REG_FPGA0_XA_LSSI_PARM      0x0840
#define REG_FPGA0_XA_RF_INT_OE      0x0860
#define REG_TX_AGC_B_CCK11_A_CCK2_11 0x086C
#define REG_FPGA0_XA_RF_SW_CTRL     0x0870   /* REG_FPGA0_XAB_RF_SW_CTRL too */
#define REG_FPGA0_XA_LSSI_READBACK  0x08A0
#define REG_HSPI_XA_READBACK        0x08B8
#define REG_FPGA1_RF_MODE           0x0900
#define REG_CCK_NEW_AGC             0x0A9C   /* Linux reads it as "0xa9c" */
#define REG_OFDM0_TRX_PATH_ENABLE   0x0C04
#define REG_OFDM0_XA_AGC_CORE1      0x0C50
#define REG_OFDM1_LSTF              0x0D00
#define REG_OFDM1_CFO_TRACKING      0x0D2C
#define REG_TX_AGC_A_RATE18_06      0x0E00
#define REG_TX_AGC_A_RATE54_24      0x0E04
#define REG_TX_AGC_A_CCK1_MCS32     0x0E08
#define REG_TX_AGC_A_MCS03_MCS00    0x0E10
#define REG_TX_AGC_A_MCS07_MCS04    0x0E14
#define REG_TX_AGC_A_MCS11_MCS08    0x0E18
#define REG_TX_AGC_A_MCS15_MCS12    0x0E1C
#define REG_USB_SPECIAL_OPTION      0xFE55
#define REG_USB_HRPWM               0xFE58
#define REG_USB_SUSPEND             0xFE10   /* "0xfe10[4]", no name in regs.h */

#define BIT(n)                      (1u << (n))

#define SYS_ISO_PWC_EV12V           BIT(15)
#define SYS_FUNC_BBRSTB             BIT(0)
#define SYS_FUNC_BB_GLB_RSTN        BIT(1)
#define SYS_FUNC_USBA               BIT(2)
#define SYS_FUNC_USBD               BIT(4)
#define SYS_FUNC_CPU_ENABLE         BIT(10)
#define SYS_FUNC_ELDR               BIT(12)
#define SYS_FUNC_DIO_RF             BIT(13)
#define APS_FSMCO_MAC_ENABLE        BIT(8)
#define APS_FSMCO_HW_SUSPEND        BIT(11)
#define APS_FSMCO_PCIE              BIT(12)
#define APS_FSMCO_HW_POWERDOWN      BIT(15)
#define APS_FSMCO_POWER_READY       BIT(17)  /* "wait till 0x04[17] = 1" */
#define SYS_CLK_ANA8M               BIT(1)
#define SYS_CLK_LOADER_ENABLE       BIT(5)
#define SYS_CLK_MAC_CLK_ENABLE      BIT(11)
#define RF_ENABLE                   BIT(0)
#define RF_RSTB                     BIT(1)
#define RF_SDMRSTB                  BIT(2)
#define EFUSE_ACCESS_ENABLE         0x69
#define EFUSE_ACCESS_DISABLE        0x00
#define MCU_FW_DL_ENABLE            BIT(0)
#define MCU_FW_DL_READY             BIT(1)
#define MCU_FW_DL_CSUM_REPORT       BIT(2)
#define MCU_WINT_INIT_READY         BIT(6)
#define MCU_FW_RAM_SEL              BIT(7)
#define SYS_CFG_CHIP_VERSION_MASK   0xF000u
#define SYS_CFG_VENDOR_ID           BIT(19)
#define SYS_CFG_TRP_VAUX_EN         BIT(23)
#define CR_HCI_TXDMA_ENABLE         BIT(0)
#define CR_HCI_RXDMA_ENABLE         BIT(1)
#define CR_TXDMA_ENABLE             BIT(2)
#define CR_RXDMA_ENABLE             BIT(3)
#define CR_PROTOCOL_ENABLE          BIT(4)
#define CR_SCHEDULE_ENABLE          BIT(5)
#define CR_MAC_TX_ENABLE            BIT(6)
#define CR_MAC_RX_ENABLE            BIT(7)
#define CR_SECURITY_ENABLE          BIT(9)
#define CR_CALTIMER_ENABLE          BIT(10)
#define MSR_LINKTYPE_STATION        0x2u
#define TRXDMA_CTRL_RXDMA_AGG_EN    BIT(2)
#define LLT_OP_MASK                 (3u << 30)
#define TXDMA_OFFSET_DROP_DATA_EN   BIT(9)
#define FWHW_TXQ_CTRL_AMPDU_RETRY   BIT(7)
#define FWHW_TXQ_CTRL_XMIT_MGMT_ACK BIT(12)
#define RESPONSE_RATE_BITMAP_ALL    0xFFFFFu
#define RESPONSE_RATE_RRSR_CCK_ONLY_1M 0xFFFF1u
#define TX_REPORT_CTRL_TIMER_ENABLE BIT(1)
#define BEACON_ATIM                 BIT(0)
#define BEACON_FUNCTION_ENABLE      BIT(3)
#define BEACON_DISABLE_TSF_UPDATE   BIT(4)
#define DRIVER_EARLY_INT_TIME       5
#define BEACON_DMA_ATIME_INT_TIME   2
#define DUAL_TSF_TX_OK              BIT(5)
#define NAV_UPPER_UNIT              128
#define RCR_ACCEPT_PHYS_MATCH       BIT(1)
#define RCR_ACCEPT_MCAST            BIT(2)
#define RCR_ACCEPT_BCAST            BIT(3)
#define RCR_CHECK_BSSID_MATCH       BIT(6)
#define RCR_CHECK_BSSID_BEACON      BIT(7)
#define RCR_ACCEPT_MGMT_FRAME       BIT(13)
#define RCR_HTC_LOC_CTRL            BIT(14)
#define RCR_APPEND_PHYSTAT          BIT(28)
#define RCR_APPEND_ICV              BIT(29)
#define RCR_APPEND_MIC              BIT(30)
#define CAM_CMD_POLLING             BIT(31)
#define CAM_CMD_WRITE               BIT(16)
#define CAM_CMD_KEY_SHIFT           3
#define SEC_CFG_TX_USE_DEFKEY       BIT(0)
#define SEC_CFG_RX_USE_DEFKEY       BIT(1)
#define SEC_CFG_TX_SEC_ENABLE       BIT(2)
#define SEC_CFG_RX_SEC_ENABLE       BIT(3)
#define SEC_CFG_TXBC_USE_DEFKEY     BIT(6)
#define SEC_CFG_RXBC_USE_DEFKEY     BIT(7)
#define USB_SPEC_USB_AGG_ENABLE     BIT(3)
#define USB_SPEC_INT_BULK_SELECT    BIT(4)
#define GPIO_MUXCFG_IO_SEL_ENBT     BIT(5)
#define LEDCFG2_DPDT_SELECT         BIT(7)
#define FPGA_RF_MODE                BIT(0)
#define FPGA_RF_MODE_CCK            BIT(24)
#define FPGA_RF_MODE_OFDM           BIT(25)
#define FPGA0_HSSI_PARM1_PI         BIT(8)
#define FPGA0_HSSI_PARM2_ADDR_SHIFT 23
#define FPGA0_HSSI_PARM2_ADDR_MASK  0x7F800000u
#define FPGA0_HSSI_PARM2_EDGE_READ  BIT(31)
#define FPGA0_HSSI_3WIRE_ADDR_LEN   0x400u
#define FPGA0_HSSI_3WIRE_DATA_LEN   0x800u
#define FPGA0_RF_RFENV              BIT(4)
#define FPGA0_RF_TRSW               BIT(5)
#define FPGA0_RF_TRSWB              BIT(6)
#define FPGA0_RF_ANTSW              BIT(8)
#define FPGA0_RF_ANTSWB             BIT(9)
#define FPGA0_RF_PAPE               BIT(10)
#define FPGA0_RF_BD_CTRL_SHIFT      16
#define OFDM_RF_PATH_RX_MASK        0x0Fu
#define OFDM_RF_PATH_TX_MASK        0xF0u
#define OFDM_RF_PATH_RX_A           BIT(0)
#define OFDM_RF_PATH_TX_A           BIT(4)
#define OFDM_LSTF_MASK              0x70000000u
#define OFDM0_X_AGC_CORE1_IGI_MASK  0x7Fu
#define IMR0_CPWM                   BIT(8)
#define IMR0_CPWM2                  BIT(9)
#define IMR0_TBDER                  BIT(26)
#define IMR0_PSTIMEOUT              BIT(29)
#define IMR1_RXFOVW                 BIT(8)
#define IMR1_TXFOVW                 BIT(9)
#define IMR1_RXERR                  BIT(10)
#define IMR1_TXERR                  BIT(11)

#define RF6052_REG_AC               0x00
#define RF6052_REG_MODE_AG          0x18
#define RF6052_REG_T_METER_8723B    0x42

#define MAX_REG_POLL                500     /* RTL8XXXU_MAX_REG_POLL */
#define FIRMWARE_POLL_MAX           1000    /* RTL8XXXU_FIRMWARE_POLL_MAX */
#define H2C_MAX_MBOX                4
#define H2C_8723B_MEDIA_STATUS_RPT  0x01
#define H2C_MACID_ROLE_AP           2

/*------------------------------------------------- reading and writing */

/*
 * Linux's `rtl8xxxu_read8` ... `_write32`, which go on after a failed
 * transfer and read whatever was in the buffer. Here the first failure is
 * kept and everything after it does nothing, so each stage reads straight
 * through as Linux's does and is checked once at its end.
 */
static void rd(struct rtl_dev *d, uint16_t addr, uint8_t *buf, unsigned n)
{
    memset(buf, 0, n);
    if (!d->io_failed && d->bus.read(d->bus.ctx, addr, buf, n) < 0)
        d->io_failed = true;
}

static void wr(struct rtl_dev *d, uint16_t addr, const uint8_t *buf, unsigned n)
{
    if (!d->io_failed && d->bus.write(d->bus.ctx, addr, buf, n) < 0)
        d->io_failed = true;
}

static uint8_t r8(struct rtl_dev *d, uint16_t addr)
{
    uint8_t b[1];
    rd(d, addr, b, 1);
    return b[0];
}

static uint16_t r16(struct rtl_dev *d, uint16_t addr)
{
    uint8_t b[2];
    rd(d, addr, b, 2);
    return get_le16(b);
}

static uint32_t r32(struct rtl_dev *d, uint16_t addr)
{
    uint8_t b[4];
    rd(d, addr, b, 4);
    return get_le32(b);
}

static void w8(struct rtl_dev *d, uint16_t addr, uint8_t v)
{
    wr(d, addr, &v, 1);
}

static void w16(struct rtl_dev *d, uint16_t addr, uint16_t v)
{
    uint8_t b[2];
    put_le16(b, v);
    wr(d, addr, b, 2);
}

static void w32(struct rtl_dev *d, uint16_t addr, uint32_t v)
{
    uint8_t b[4];
    put_le32(b, v);
    wr(d, addr, b, 4);
}

static void pause_us(struct rtl_dev *d, unsigned us)
{
    d->paused_us += us;
    if (d->bus.pause_us != NULL)
        d->bus.pause_us(d->bus.ctx, us);
}

/* A stage ends: RTL_OK, or the stage kept and the transfer's failure said. */
static int stage_end(struct rtl_dev *d, int r)
{
    if (r == RTL_OK && d->io_failed)
        r = RTL_ERR_SHORT;
    return r;
}

/*----------------------------------------------- the radio's registers */

/* rtl8xxxu_write_rfreg, path A: one baseband write and a microsecond. */
static void rf_write(struct rtl_dev *d, uint8_t reg, uint32_t value)
{
    w32(d, REG_FPGA0_XA_LSSI_PARM, rtl_lssi_word(reg, value));
    pause_us(d, 1);
}

/*
 * rtl8xxxu_read_rfreg, path A: the address latched by the read edge's
 * rise in HSSI parameter 2, then the value read back from the LSSI or the
 * HSPI readback, whichever parameter 1 says is in use.
 */
static uint32_t rf_read(struct rtl_dev *d, uint8_t reg)
{
    uint32_t hssia = r32(d, REG_FPGA0_XA_HSSI_PARM2);
    uint32_t v = hssia;

    v &= ~FPGA0_HSSI_PARM2_ADDR_MASK;
    v |= (uint32_t)reg << FPGA0_HSSI_PARM2_ADDR_SHIFT;
    v |= FPGA0_HSSI_PARM2_EDGE_READ;
    hssia &= ~FPGA0_HSSI_PARM2_EDGE_READ;
    w32(d, REG_FPGA0_XA_HSSI_PARM2, hssia);
    pause_us(d, 10);
    w32(d, REG_FPGA0_XA_HSSI_PARM2, v);
    pause_us(d, 100);
    hssia |= FPGA0_HSSI_PARM2_EDGE_READ;
    w32(d, REG_FPGA0_XA_HSSI_PARM2, hssia);
    pause_us(d, 10);

    if (r32(d, REG_FPGA0_XA_HSSI_PARM1) & FPGA0_HSSI_PARM1_PI)
        v = r32(d, REG_HSPI_XA_READBACK);
    else
        v = r32(d, REG_FPGA0_XA_LSSI_READBACK);
    return v & 0xFFFFFu;
}

/*------------------------------------------------------------ the names */

const char *rtl_stage_name(enum rtl_stage stage)
{
    switch (stage) {
    case RTL_STAGE_NONE:           return "nothing";
    case RTL_STAGE_IDENTIFY:       return "identification";
    case RTL_STAGE_EFUSE:          return "efuse";
    case RTL_STAGE_POWER:          return "power";
    case RTL_STAGE_QUEUES:         return "queues";
    case RTL_STAGE_FIRMWARE:       return "firmware download";
    case RTL_STAGE_FIRMWARE_CSUM:  return "firmware checksum";
    case RTL_STAGE_FIRMWARE_START: return "firmware start";
    case RTL_STAGE_MAC:            return "MAC tables";
    case RTL_STAGE_BASEBAND:       return "baseband tables";
    case RTL_STAGE_RADIO:          return "radio tables";
    case RTL_STAGE_LLT:            return "page table";
    case RTL_STAGE_SETUP:          return "setup";
    case RTL_STAGE_START:          return "start";
    case RTL_STAGE_RUNNING:        return "running";
    }
    return "?";
}

void rtl_dev_rx_ctx(const struct rtl_dev *d, struct rtl_rx_ctx *out)
{
    out->chip = d->info.chip;
    out->chip_cut = d->chip_cut;
    out->cck_new_agc = d->cck_new_agc;
}

/*------------------------------------------------------------ the probe */

/* rtl8188eu_identify_chip (8188e.c) */
static int identify(struct rtl_dev *d)
{
    uint32_t sys_cfg = r32(d, REG_SYS_CFG);

    d->chip_cut = (uint8_t)((sys_cfg & SYS_CFG_CHIP_VERSION_MASK) >> 12);
    if (d->io_failed)
        return RTL_ERR_SHORT;
    if (sys_cfg & SYS_CFG_TRP_VAUX_EN)             /* "Unsupported test chip" */
        return RTL_ERR_CHIP;
    if (d->chip_cut == 8)                          /* "cut I is not supported" */
        return RTL_ERR_CHIP;
    d->vendor_umc = (sys_cfg & SYS_CFG_VENDOR_ID) != 0;  /* _identify_vendor_1bit */
    return RTL_OK;
}

/* rtl8xxxu_read_efuse8: the address in bytes 1 and 2 of REG_EFUSE_CTRL,
 * bit 31 cleared to ask, polled until the chip sets it again. */
static int efuse_read8(struct rtl_dev *d, unsigned offset, uint8_t *out)
{
    uint8_t v;
    uint32_t v32;
    int i;

    w8(d, REG_EFUSE_CTRL + 1, (uint8_t)(offset & 0xFF));
    v = r8(d, REG_EFUSE_CTRL + 2);
    v = (uint8_t)((v & 0xFC) | ((offset >> 8) & 0x03));
    w8(d, REG_EFUSE_CTRL + 2, v);
    v = r8(d, REG_EFUSE_CTRL + 3);
    w8(d, REG_EFUSE_CTRL + 3, v & 0x7F);

    v32 = r32(d, REG_EFUSE_CTRL);
    for (i = 0; i < MAX_REG_POLL; i++) {
        v32 = r32(d, REG_EFUSE_CTRL);
        if (d->io_failed)
            return RTL_ERR_SHORT;
        if (v32 & BIT(31))
            break;
    }
    if (i == MAX_REG_POLL)
        return RTL_ERR_SHORT;

    pause_us(d, 50);
    v32 = r32(d, REG_EFUSE_CTRL);
    *out = (uint8_t)(v32 & 0xFF);
    return d->io_failed ? RTL_ERR_SHORT : RTL_OK;
}

/* rtl8xxxu_read_efuse, then rtl8188eu_parse_efuse. */
static int read_efuse(struct rtl_dev *d)
{
    struct rtl_efuse_walk w;
    uint16_t v16;
    int r;

    /* Read and not acted on, as in Linux (`has_eeprom`, `boot_eeprom`
     * are kept and never used); the 8188E is not multi-function. */
    (void)r16(d, REG_9346CR);

    w8(d, REG_EFUSE_ACCESS, EFUSE_ACCESS_ENABLE);

    v16 = r16(d, REG_SYS_ISO_CTRL);                /* 1.2 V from VDDON */
    if (!(v16 & SYS_ISO_PWC_EV12V))
        w16(d, REG_SYS_ISO_CTRL, v16 | SYS_ISO_PWC_EV12V);
    v16 = r16(d, REG_SYS_FUNC);                    /* the loader out of reset */
    if (!(v16 & SYS_FUNC_ELDR))
        w16(d, REG_SYS_FUNC, v16 | SYS_FUNC_ELDR);
    v16 = r16(d, REG_SYS_CLKR);                    /* its clock */
    if (!(v16 & SYS_CLK_LOADER_ENABLE) || !(v16 & SYS_CLK_ANA8M))
        w16(d, REG_SYS_CLKR, v16 | SYS_CLK_LOADER_ENABLE | SYS_CLK_ANA8M);

    rtl_efuse_begin(&w);
    do {
        uint8_t b;
        r = efuse_read8(d, w.at, &b);
        if (r != RTL_OK)
            break;
        r = rtl_efuse_feed(&w, b);
    } while (r == 1);

    w8(d, REG_EFUSE_ACCESS, EFUSE_ACCESS_DISABLE);
    if (r < 0)
        return r;
    if (d->io_failed)
        return RTL_ERR_SHORT;

    r = rtl_efuse_parse_8188e(w.map, &d->efuse);
    if (r != RTL_OK)
        return r;
    memcpy(d->mac, d->efuse.mac, 6);
    return RTL_OK;
}

/* `rtl8xxxu_probe` up to the firmware; run by a stepper (`rtl8xxxu.h`). */
static int probe(struct rtl_dev *d, const struct rtl_bus *bus,
                 uint16_t vendor, uint16_t product, unsigned out_eps)
{
    int r;

    memset(d, 0, sizeof(*d));
    d->bus = *bus;
    d->stage = RTL_STAGE_IDENTIFY;
    if (!rtl_chip_from_usb(vendor, product, &d->info))
        return RTL_ERR_CHIP;
    if (d->info.chip != RTL_CHIP_8188E)
        return RTL_ERR_CHIP;                       /* the 8192F's half is to come */

    r = identify(d);
    if (r != RTL_OK)
        return r;

    d->stage = RTL_STAGE_QUEUES;
    r = rtl_queue_plan(&d->info, out_eps, &d->queues);
    if (r != RTL_OK)
        return r;

    d->stage = RTL_STAGE_EFUSE;
    r = read_efuse(d);
    if (r != RTL_OK)
        return r;
    d->stage = RTL_STAGE_NONE;
    return RTL_OK;
}

/*----------------------------------------------------------- power */

/* rtl8188e_disabled_to_emu, rtl8188e_emu_to_active, rtl8188eu_power_on
 * (8188e.c) */
static int power_on(struct rtl_dev *d)
{
    uint16_t v16;
    uint32_t v32;
    uint8_t v8;
    int count;

    v16 = r16(d, REG_APS_FSMCO);
    v16 &= (uint16_t)~(APS_FSMCO_HW_SUSPEND | APS_FSMCO_PCIE);
    w16(d, REG_APS_FSMCO, v16);

    for (count = MAX_REG_POLL; count; count--) {
        v32 = r32(d, REG_APS_FSMCO);
        if (d->io_failed)
            return RTL_ERR_SHORT;
        if (v32 & APS_FSMCO_POWER_READY)
            break;
        pause_us(d, 10);
    }
    if (!count)
        return RTL_ERR_SHORT;

    v8 = r8(d, REG_SYS_FUNC);                      /* reset the baseband */
    v8 &= (uint8_t)~(SYS_FUNC_BBRSTB | SYS_FUNC_BB_GLB_RSTN);
    w8(d, REG_SYS_FUNC, v8);

    v32 = r32(d, REG_AFE_XTAL_CTRL);               /* "0x24[23] schmit trigger" */
    w32(d, REG_AFE_XTAL_CTRL, v32 | BIT(23));

    v16 = r16(d, REG_APS_FSMCO);                   /* HWPDN off */
    w16(d, REG_APS_FSMCO, v16 & (uint16_t)~APS_FSMCO_HW_POWERDOWN);
    v16 = r16(d, REG_APS_FSMCO);                   /* WL suspend off */
    w16(d, REG_APS_FSMCO, v16 & (uint16_t)~(APS_FSMCO_HW_SUSPEND | APS_FSMCO_PCIE));

    v32 = r32(d, REG_APS_FSMCO);                   /* set, then poll until 0 */
    w32(d, REG_APS_FSMCO, v32 | APS_FSMCO_MAC_ENABLE);
    for (count = MAX_REG_POLL; count; count--) {
        v32 = r32(d, REG_APS_FSMCO);
        if (d->io_failed)
            return RTL_ERR_SHORT;
        if (!(v32 & APS_FSMCO_MAC_ENABLE))
            break;
        pause_us(d, 10);
    }
    if (!count)
        return RTL_ERR_SHORT;

    v8 = r8(d, REG_LPLDO_CTRL);                    /* LDO normal mode */
    w8(d, REG_LPLDO_CTRL, v8 & (uint8_t)~BIT(4));

    /* "We do not set CR_MAC_TX_ENABLE | CR_MAC_RX_ENABLE here due to a
     * hardware bug in the 88E": they wait until after REG_TRXFF_BNDY. */
    w16(d, REG_CR, CR_HCI_TXDMA_ENABLE | CR_HCI_RXDMA_ENABLE | CR_TXDMA_ENABLE
                   | CR_RXDMA_ENABLE | CR_PROTOCOL_ENABLE | CR_SCHEDULE_ENABLE
                   | CR_SECURITY_ENABLE | CR_CALTIMER_ENABLE);
    return stage_end(d, RTL_OK);
}

/*-------------------------------------------------------- the firmware */

/* rtl8188eu_reset_8051 (8188e.c) */
static void reset_8051(struct rtl_dev *d)
{
    uint16_t f = r16(d, REG_SYS_FUNC);

    f &= (uint16_t)~SYS_FUNC_CPU_ENABLE;
    w16(d, REG_SYS_FUNC, f);
    f |= SYS_FUNC_CPU_ENABLE;
    w16(d, REG_SYS_FUNC, f);
}

/* rtl8xxxu_download_firmware */
static int download_firmware(struct rtl_dev *d, const uint8_t *file)
{
    struct rtl_fw_block b;
    uint8_t v8;
    uint16_t v16;
    uint32_t v32;

    v8 = r8(d, REG_SYS_FUNC + 1);
    w8(d, REG_SYS_FUNC + 1, v8 | 4);
    v16 = r16(d, REG_SYS_FUNC);                    /* 8051 enable */
    w16(d, REG_SYS_FUNC, v16 | SYS_FUNC_CPU_ENABLE);

    v8 = r8(d, REG_MCU_FW_DL);
    if (v8 & MCU_FW_RAM_SEL) {                     /* "already running" */
        w8(d, REG_MCU_FW_DL, 0x00);
        reset_8051(d);
    }

    v8 = r8(d, REG_MCU_FW_DL);                     /* download enable */
    w8(d, REG_MCU_FW_DL, v8 | MCU_FW_DL_ENABLE);
    v32 = r32(d, REG_MCU_FW_DL);                   /* 8051 reset */
    w32(d, REG_MCU_FW_DL, v32 & ~BIT(19));
    v8 = r8(d, REG_MCU_FW_DL);                     /* checksum reset */
    w8(d, REG_MCU_FW_DL, v8 | MCU_FW_DL_CSUM_REPORT);

    for (unsigned n = 0; rtl_fw_block(&d->info, &d->fw, n, &b); n++) {
        if (b.new_page) {
            v8 = (uint8_t)(r8(d, REG_MCU_FW_DL + 2) & 0xF8);
            w8(d, REG_MCU_FW_DL + 2, (uint8_t)(v8 | b.page));
        }
        wr(d, b.addr, file + b.from, b.bytes);
        if (d->io_failed)
            break;
    }

    /* "MCU firmware download disable", after a failure too, as Linux's
     * fw_abort - so it is written even if a block was refused. */
    {
        bool failed = d->io_failed;
        d->io_failed = false;
        v16 = r16(d, REG_MCU_FW_DL);
        w16(d, REG_MCU_FW_DL, v16 & (uint16_t)~MCU_FW_DL_ENABLE);
        d->io_failed = d->io_failed || failed;
    }
    return stage_end(d, RTL_OK);
}

/* rtl8xxxu_start_firmware */
static int start_firmware(struct rtl_dev *d)
{
    uint32_t v32 = 0;
    int i;

    d->stage = RTL_STAGE_FIRMWARE_CSUM;
    for (i = 0; i < FIRMWARE_POLL_MAX; i++) {
        v32 = r32(d, REG_MCU_FW_DL);
        if (d->io_failed)
            return RTL_ERR_SHORT;
        if (v32 & MCU_FW_DL_CSUM_REPORT)
            break;
    }
    if (i == FIRMWARE_POLL_MAX)
        return RTL_ERR_SIGNATURE;                  /* "checksum poll timed out" */

    d->stage = RTL_STAGE_FIRMWARE_START;
    v32 = r32(d, REG_MCU_FW_DL);
    v32 |= MCU_FW_DL_READY;
    v32 &= ~MCU_WINT_INIT_READY;
    w32(d, REG_MCU_FW_DL, v32);

    reset_8051(d);                                 /* "for the firmware to start" */

    for (i = 0; i < FIRMWARE_POLL_MAX; i++) {
        v32 = r32(d, REG_MCU_FW_DL);
        if (d->io_failed)
            return RTL_ERR_SHORT;
        if (v32 & MCU_WINT_INIT_READY)
            break;
        pause_us(d, 100);
    }
    if (i == FIRMWARE_POLL_MAX)
        return RTL_ERR_SHORT;                      /* "Firmware failed to start" */
    /* The 8188E has no `init_reg_hmtfr`. */
    return RTL_OK;
}

/*------------------------------------------------------------- tables */

/* rtl8xxxu_init_mac */
static void init_mac(struct rtl_dev *d, const struct rtl_tables *t)
{
    for (size_t i = 0; i < t->mac_count; i++)
        w8(d, t->mac[i].reg, t->mac[i].val);
    w16(d, REG_MAX_AGGR_NUM, 0x0707);              /* the 8188E's */
}

/* rtl8xxxu_init_phy_regs */
static void init_phy_regs(struct rtl_dev *d, const struct rtl_reg32 *t, size_t n)
{
    for (size_t i = 0; i < n; i++) {
        w32(d, t[i].reg, t[i].val);
        pause_us(d, 1);
    }
}

/* rtl8188f_set_crystal_cap (8188f.c): XTAL1 bits 22-17, XTAL0 16-11. */
static void set_crystal_cap(struct rtl_dev *d, uint8_t cap)
{
    uint32_t v32;

    if (cap == d->crystal_cap)
        return;
    v32 = r32(d, REG_AFE_XTAL_CTRL);
    v32 &= ~(0x3Fu << 17 | 0x3Fu << 11);
    v32 |= (uint32_t)(cap & 0x3F) << 17 | (uint32_t)(cap & 0x3F) << 11;
    w32(d, REG_AFE_XTAL_CTRL, v32);
    d->crystal_cap = cap;
}

/* rtl8xxxu_init_phy_bb with rtl8188eu_init_phy_bb (8188e.c). One transmit
 * and one receive path, so no 1T2R patch. */
static void init_phy_bb(struct rtl_dev *d, const struct rtl_tables *t)
{
    uint16_t v16 = r16(d, REG_SYS_FUNC);

    w16(d, REG_SYS_FUNC, v16 | SYS_FUNC_BB_GLB_RSTN | SYS_FUNC_BBRSTB | SYS_FUNC_DIO_RF);
    /* "Per vendor driver, run power sequence before init of RF" */
    w8(d, REG_RF_CTRL, RF_ENABLE | RF_RSTB | RF_SDMRSTB);
    w8(d, REG_SYS_FUNC, SYS_FUNC_USBA | SYS_FUNC_USBD | SYS_FUNC_BB_GLB_RSTN
                        | SYS_FUNC_BBRSTB);
    init_phy_regs(d, t->phy, t->phy_count);
    init_phy_regs(d, t->agc, t->agc_count);
    set_crystal_cap(d, d->efuse.crystal_cap);
}

/* rtl8xxxu_init_phy_rf with rtl8xxxu_init_rf_regs, path A */
static void init_phy_rf(struct rtl_dev *d, const struct rtl_tables *t)
{
    uint16_t rfenv, v16;
    uint32_t v32;

    rfenv = (uint16_t)(r16(d, REG_FPGA0_XA_RF_SW_CTRL) & FPGA0_RF_RFENV);

    v32 = r32(d, REG_FPGA0_XA_RF_INT_OE);
    w32(d, REG_FPGA0_XA_RF_INT_OE, v32 | BIT(20));
    pause_us(d, 1);
    v32 = r32(d, REG_FPGA0_XA_RF_INT_OE);
    w32(d, REG_FPGA0_XA_RF_INT_OE, v32 | BIT(4));
    pause_us(d, 1);

    v32 = r32(d, REG_FPGA0_XA_HSSI_PARM2);
    w32(d, REG_FPGA0_XA_HSSI_PARM2, v32 & ~FPGA0_HSSI_3WIRE_ADDR_LEN);
    pause_us(d, 1);
    v32 = r32(d, REG_FPGA0_XA_HSSI_PARM2);
    w32(d, REG_FPGA0_XA_HSSI_PARM2, v32 & ~FPGA0_HSSI_3WIRE_DATA_LEN);
    pause_us(d, 1);

    for (size_t i = 0; i < t->radio_count; i++) {
        unsigned wait = rtl_rf_delay_us(t->radio[i].reg);
        if (wait) {
            pause_us(d, wait);
            continue;
        }
        rf_write(d, t->radio[i].reg, t->radio[i].val);
        pause_us(d, 1);
    }

    v16 = r16(d, REG_FPGA0_XA_RF_SW_CTRL);
    v16 = (uint16_t)((v16 & ~FPGA0_RF_RFENV) | rfenv);
    w16(d, REG_FPGA0_XA_RF_SW_CTRL, v16);
}

/*---------------------------------------------------- queues and pages */

/* rtl8xxxu_init_llt_table, with rtl8xxxu_llt_write's twenty polls. */
static int init_llt(struct rtl_dev *d)
{
    uint8_t address, data;

    for (unsigned n = 0; rtl_llt_entry(&d->info, n, &address, &data); n++) {
        int count = 0;
        bool done = false;

        w32(d, REG_LLT_INIT, rtl_llt_word(address, data));
        do {
            uint32_t v = r32(d, REG_LLT_INIT);
            if (d->io_failed)
                return RTL_ERR_SHORT;
            if ((v & LLT_OP_MASK) == 0) {          /* LLT_OP_INACTIVE */
                done = true;
                break;
            }
        } while (count++ < 20);
        if (!done)
            return RTL_ERR_SHORT;
    }
    return RTL_OK;
}

/* rtl8xxxu_init_queue_reserved_page, rtl8xxxu_init_queue_priority's
 * register half (`rtl_queue_plan` is the arithmetic). */
static void init_queues(struct rtl_dev *d, bool reserved_pages)
{
    uint16_t v16;

    if (reserved_pages) {
        w32(d, REG_RQPN_NPQ, d->queues.rqpn_npq);
        w32(d, REG_RQPN, d->queues.rqpn);
    }
    v16 = r16(d, REG_TRXDMA_CTRL);
    w16(d, REG_TRXDMA_CTRL, (uint16_t)((v16 & 0x7) | d->queues.trxdma));
}

/*------------------------------------------------------- transmit power */

/* rtl8188f_set_tx_power (8188f.c), which the 8188E's fileops name. */
static void set_tx_power(struct rtl_dev *d, unsigned channel)
{
    struct rtl_tx_power p;
    uint32_t v32, ofdm, mcs;

    if (rtl_tx_power_8188e(&d->efuse, channel, &p) != RTL_OK)
        return;

    v32 = r32(d, REG_TX_AGC_A_CCK1_MCS32);
    v32 = (v32 & 0xFFFF00FFu) | (uint32_t)p.cck << 8;
    w32(d, REG_TX_AGC_A_CCK1_MCS32, v32);

    v32 = r32(d, REG_TX_AGC_B_CCK11_A_CCK2_11);
    v32 = (v32 & 0xFFu) | (uint32_t)p.cck << 8 | (uint32_t)p.cck << 16
          | (uint32_t)p.cck << 24;
    w32(d, REG_TX_AGC_B_CCK11_A_CCK2_11, v32);

    ofdm = p.ofdm * 0x01010101u;
    w32(d, REG_TX_AGC_A_RATE18_06, ofdm);
    w32(d, REG_TX_AGC_A_RATE54_24, ofdm);

    mcs = p.mcs * 0x01010101u;
    w32(d, REG_TX_AGC_A_MCS03_MCS00, mcs);
    w32(d, REG_TX_AGC_A_MCS07_MCS04, mcs);
    w32(d, REG_TX_AGC_A_MCS11_MCS08, mcs);
    w32(d, REG_TX_AGC_A_MCS15_MCS12, mcs);
}

/*------------------------------------------------------- calibration */

/* rtl8723a_phy_lc_calibrate, which the 8188E's fileops name: one transmit
 * path, no S0S1. */
static void lc_calibrate(struct rtl_dev *d)
{
    uint32_t lstf = r32(d, REG_OFDM1_LSTF), rf_amode = 0, v32;

    if (lstf & OFDM_LSTF_MASK) {                   /* continuous TX off */
        w32(d, REG_OFDM1_LSTF, lstf & ~OFDM_LSTF_MASK);
        rf_amode = rf_read(d, RF6052_REG_AC);
        rf_write(d, RF6052_REG_AC, (rf_amode & 0x8FFFFu) | 0x10000u);
    } else {
        w8(d, REG_TXPAUSE, 0xFF);                  /* "block all queues" */
    }

    v32 = rf_read(d, RF6052_REG_MODE_AG);
    rf_write(d, RF6052_REG_MODE_AG, v32 | 0x08000u);
    pause_us(d, 100000);                           /* msleep(100) */

    if (lstf & OFDM_LSTF_MASK) {
        w32(d, REG_OFDM1_LSTF, lstf);
        rf_write(d, RF6052_REG_AC, rf_amode);
    } else {
        w8(d, REG_TXPAUSE, 0x00);
    }
}

/*------------------------------------------------------- the bring-up */

static void set_spec_sifs(struct rtl_dev *d, uint16_t cck, uint16_t ofdm)
{
    w16(d, REG_SPEC_SIFS, (uint16_t)((cck & 0xFF) | (ofdm & 0xFF) << 8));
}

static void set_retry(struct rtl_dev *d, uint16_t short_retry, uint16_t long_retry)
{
    w16(d, REG_RETRY_LIMIT, (uint16_t)((short_retry << 8 & 0x3F00)
                                       | (long_retry & 0x003F)));
}

/* rtl8xxxu_init_device, for the 8188E, in its order. */
static int init_device(struct rtl_dev *d, const uint8_t *file)
{
    struct rtl_tables t;
    uint8_t v8;
    uint16_t v16;
    uint32_t v32;
    int r;

    if (!rtl_init_tables(d->info.chip, &t))
        return RTL_ERR_CHIP;

    d->stage = RTL_STAGE_POWER;
    v8 = r8(d, REG_CR);
    v16 = r16(d, REG_SYS_CLKR);
    d->mac_was_powered = !(v8 == 0xEA || !(v16 & SYS_CLK_MAC_CLK_ENABLE));
    r = power_on(d);
    if (r != RTL_OK)
        return r;

    d->stage = RTL_STAGE_QUEUES;
    init_queues(d, !d->mac_was_powered);
    w16(d, REG_TRXFF_BNDY + 2, d->info.trxff_boundary);   /* RX page boundary */
    r = stage_end(d, RTL_OK);
    if (r != RTL_OK)
        return r;

    /* No `hw_feature_report` on the 8188E: nothing to request. Linux
     * retries the download five times on a failed transfer; a USB
     * transfer that fails here is not one that a retry mends. */
    d->stage = RTL_STAGE_FIRMWARE;
    r = download_firmware(d, file);
    if (r != RTL_OK)
        return r;
    r = start_firmware(d);
    if (r != RTL_OK)
        return r;

    d->stage = RTL_STAGE_MAC;
    init_mac(d, &t);
    if ((r = stage_end(d, RTL_OK)) != RTL_OK)
        return r;

    d->stage = RTL_STAGE_BASEBAND;
    init_phy_bb(d, &t);
    if ((r = stage_end(d, RTL_OK)) != RTL_OK)
        return r;

    d->stage = RTL_STAGE_RADIO;
    init_phy_rf(d, &t);
    if ((r = stage_end(d, RTL_OK)) != RTL_OK)
        return r;

    d->stage = RTL_STAGE_SETUP;
    /* The RF switch control: 0x07000760, as the PHY table already set it. */
    w32(d, REG_FPGA0_XA_RF_SW_CTRL,
        FPGA0_RF_TRSW | FPGA0_RF_TRSWB | FPGA0_RF_ANTSW | FPGA0_RF_ANTSWB
        | ((FPGA0_RF_ANTSW | FPGA0_RF_ANTSWB) << FPGA0_RF_BD_CTRL_SHIFT)
        | FPGA0_RF_PAPE | (FPGA0_RF_PAPE << FPGA0_RF_BD_CTRL_SHIFT));

    if (!d->mac_was_powered) {                     /* the TX buffer's boundary */
        v8 = (uint8_t)(d->info.tx_pages + 1);
        w8(d, REG_TXPKTBUF_BCNQ_BDNY, v8);
        w8(d, REG_TXPKTBUF_MGQ_BDNY, v8);
        w8(d, REG_TXPKTBUF_WMAC_LBK_BF_HD, v8);
        w8(d, REG_TRXFF_BNDY, v8);
        w8(d, REG_TDECTRL + 1, v8);
    }

    /* PBP_PAGE_SIZE_128 for both directions. */
    w8(d, REG_PBP, (uint8_t)(1u << 0 | 1u << 4));

    if (!d->mac_was_powered) {
        d->stage = RTL_STAGE_LLT;
        r = init_llt(d);
        if (r != RTL_OK)
            return r;
        d->stage = RTL_STAGE_SETUP;

        /* rtl8188e_usb_quirks: TX and RX on only now, after the boundary. */
        v16 = r16(d, REG_CR);
        w16(d, REG_CR, v16 | CR_MAC_TX_ENABLE | CR_MAC_RX_ENABLE);
        v32 = r32(d, REG_TXDMA_OFFSET_CHK);        /* rtl8xxxu_gen2_usb_quirks */
        w32(d, REG_TXDMA_OFFSET_CHK, v32 | TXDMA_OFFSET_DROP_DATA_EN);
        w8(d, REG_EARLY_MODE_CONTROL_8188E + 3, 0x01);  /* "Pre-TX enable WEP/TKIP" */

        /* TX reports: type 1 and the timer's type 2 (`has_tx_report`). */
        v8 = r8(d, REG_TX_REPORT_CTRL);
        w8(d, REG_TX_REPORT_CTRL, (uint8_t)(v8 | BIT(0) | TX_REPORT_CTRL_TIMER_ENABLE));
        w8(d, REG_TX_REPORT_CTRL + 1, 0x02);       /* "MAX RPT MACID" */
        w16(d, REG_TX_REPORT_TIME, 0xCDF0);        /* in 32 us */
        v8 = r8(d, 0xA3);                          /* "tmp ps ?" */
        w8(d, 0xA3, v8 & 0xF8);
    }

    w8(d, REG_RX_DRVINFO_SZ, 4);                   /* the PHY status, in 8 bytes */

    w32(d, REG_HISR0, 0xFFFFFFFFu);
    w32(d, REG_HIMR0, IMR0_PSTIMEOUT | IMR0_TBDER | IMR0_CPWM | IMR0_CPWM2);
    w32(d, REG_HIMR1, IMR1_TXERR | IMR1_RXERR | IMR1_TXFOVW | IMR1_RXFOVW);
    v8 = r8(d, REG_USB_SPECIAL_OPTION);
    w8(d, REG_USB_SPECIAL_OPTION, v8 | USB_SPEC_INT_BULK_SELECT);

    d->rcr = RCR_ACCEPT_PHYS_MATCH | RCR_ACCEPT_MCAST | RCR_ACCEPT_BCAST
             | RCR_ACCEPT_MGMT_FRAME | RCR_HTC_LOC_CTRL | RCR_APPEND_PHYSTAT
             | RCR_APPEND_ICV | RCR_APPEND_MIC;
    w32(d, REG_RCR, d->rcr);
    w32(d, REG_MAR, 0xFFFFFFFFu);                  /* every multicast */
    w32(d, REG_MAR + 4, 0xFFFFFFFFu);

    v32 = r32(d, REG_RESPONSE_RATE_SET);
    w32(d, REG_RESPONSE_RATE_SET,
        (v32 & ~RESPONSE_RATE_BITMAP_ALL) | RESPONSE_RATE_RRSR_CCK_ONLY_1M);

    set_spec_sifs(d, 0x10, 0x10);
    set_retry(d, 0x30, 0x30);
    set_spec_sifs(d, 0x0A, 0x10);

    w16(d, REG_MAC_SPEC_SIFS, 0x100A);             /* EDCA */
    w16(d, REG_SIFS_CCK, 0x100A);
    w16(d, REG_SIFS_OFDM, 0x100A);
    w32(d, REG_EDCA_BE_PARAM, 0x005EA42Bu);
    w32(d, REG_EDCA_BK_PARAM, 0x0000A44Fu);
    w32(d, REG_EDCA_VI_PARAM, 0x005EA324u);
    w32(d, REG_EDCA_VO_PARAM, 0x002FA226u);

    w32(d, REG_DARFRC, 0x00000000u);               /* rate fallback retries */
    w32(d, REG_DARFRC + 4, 0x10080404u);
    w32(d, REG_RARFRC, 0x04030201u);
    w32(d, REG_RARFRC + 4, 0x08070605u);

    v8 = r8(d, REG_FWHW_TXQ_CTRL);
    w8(d, REG_FWHW_TXQ_CTRL, v8 | FWHW_TXQ_CTRL_AMPDU_RETRY);
    w8(d, REG_ACKTO, 0x40);

    w16(d, REG_BEACON_CTRL, BEACON_DISABLE_TSF_UPDATE | BEACON_DISABLE_TSF_UPDATE << 8);
    w16(d, REG_TBTT_PROHIBIT, 0x6404);
    w8(d, REG_DRIVER_EARLY_INT, DRIVER_EARLY_INT_TIME);
    w8(d, REG_BEACON_DMA_TIME, BEACON_DMA_ATIME_INT_TIME);
    w16(d, REG_BEACON_TCFG, 0x660F);

    /* No `init_burst`; rtl8188eu_init_aggregation turns aggregation off. */
    v8 = r8(d, REG_USB_SPECIAL_OPTION);
    w8(d, REG_USB_SPECIAL_OPTION, v8 & (uint8_t)~USB_SPEC_USB_AGG_ENABLE);
    v8 = r8(d, REG_TRXDMA_CTRL);
    w8(d, REG_TRXDMA_CTRL, v8 & (uint8_t)~TRXDMA_CTRL_RXDMA_AGG_EN);

    w16(d, REG_PKT_VO_VI_LIFE_TIME, 0x0400);       /* 256 ms */
    w16(d, REG_PKT_BE_BK_LIFE_TIME, 0x0400);

    v32 = r32(d, REG_FPGA0_RF_MODE);               /* CCK and OFDM on */
    w32(d, REG_FPGA0_RF_MODE, v32 | FPGA_RF_MODE_CCK | FPGA_RF_MODE_OFDM);

    w32(d, REG_CAM_CMD, CAM_CMD_POLLING | BIT(30));  /* every CAM entry invalid */

    set_tx_power(d, 1);                            /* "default power levels" */

    v8 = r8(d, REG_LEDCFG2);                       /* the 8051 picks the antenna */
    w8(d, REG_LEDCFG2, v8 | LEDCFG2_DPDT_SELECT);

    w8(d, REG_HWSEQ_CTRL, 0xFF);
    w32(d, REG_BAR_MODE_CTRL, 0x0201FFFFu);

    v8 = r8(d, REG_GPIO_MUXCFG);
    w8(d, REG_GPIO_MUXCFG, v8 & (uint8_t)~GPIO_MUXCFG_IO_SEL_ENBT);

    lc_calibrate(d);
    /* rtl8188eu_phy_iq_calibrate is not done yet (`docs/wifi.md` W7): the
     * radio works uncalibrated, with a worse signal, until it is. */

    rf_write(d, RF6052_REG_T_METER_8723B, 0x37CF8);  /* the thermal meter on */

    w8(d, REG_NAV_UPPER, (uint8_t)((30000 + NAV_UPPER_UNIT - 1) / NAV_UPPER_UNIT));
    w8(d, REG_USB_HRPWM, 0x00);

    v32 = r32(d, REG_FWHW_TXQ_CTRL);               /* ACK for management frames */
    w32(d, REG_FWHW_TXQ_CTRL, v32 | FWHW_TXQ_CTRL_XMIT_MGMT_ACK);

    d->cck_new_agc = (r32(d, REG_CCK_NEW_AGC) & BIT(17)) != 0;
    (void)r32(d, REG_OFDM1_CFO_TRACKING);          /* read for its ATC bit;
                                                    * no CFO tracking yet */
    return stage_end(d, RTL_OK);
}

/* rtl8xxxu_stop_tx_beacon */
static void stop_tx_beacon(struct rtl_dev *d)
{
    uint8_t v8 = r8(d, REG_FWHW_TXQ_CTRL + 2);

    w8(d, REG_FWHW_TXQ_CTRL + 2, v8 & (uint8_t)~BIT(6));
    w8(d, REG_TBTT_PROHIBIT + 1, 0x64);
    v8 = r8(d, REG_TBTT_PROHIBIT + 2);
    w8(d, REG_TBTT_PROHIBIT + 2, v8 & (uint8_t)~BIT(0));
}

/* rtl8xxxu_configure_filter: a station's, with or without
 * FIF_BCN_PRBRESP_PROMISC, which mac80211 sets while scanning. */
static void set_filter(struct rtl_dev *d, bool every_bss)
{
    if (every_bss)
        d->rcr &= ~(RCR_CHECK_BSSID_BEACON | RCR_CHECK_BSSID_MATCH);
    else
        d->rcr |= RCR_CHECK_BSSID_BEACON | RCR_CHECK_BSSID_MATCH;
    w32(d, REG_RCR, d->rcr);
}

/* The rest of the bring-up; run by a stepper (`rtl8xxxu.h`). */
static int start(struct rtl_dev *d, const uint8_t *fw, size_t fw_bytes)
{
    uint8_t v8;
    uint32_t v32;
    int r;

    d->stage = RTL_STAGE_FIRMWARE;
    r = rtl_parse_firmware(d->info.chip, fw, fw_bytes, &d->fw);
    if (r != RTL_OK)
        return r;

    r = init_device(d, fw);
    if (r != RTL_OK)
        return r;

    d->stage = RTL_STAGE_START;
    /* rtl8xxxu_start: rtl8188e_enable_rf (8188e.c) ... */
    w8(d, REG_RF_CTRL, RF_ENABLE | RF_RSTB | RF_SDMRSTB);
    v32 = r32(d, REG_OFDM0_TRX_PATH_ENABLE);
    v32 &= ~(OFDM_RF_PATH_RX_MASK | OFDM_RF_PATH_TX_MASK);
    w32(d, REG_OFDM0_TRX_PATH_ENABLE, v32 | OFDM_RF_PATH_RX_A | OFDM_RF_PATH_TX_A);
    w8(d, REG_TXPAUSE, 0x00);
    /* ... "Accept all data and mgmt frames", and the initial gain. */
    w16(d, REG_RXFLTMAP2, 0xFFFF);
    w16(d, REG_RXFLTMAP0, 0xFFFF);
    v32 = r32(d, REG_OFDM0_XA_AGC_CORE1);
    w32(d, REG_OFDM0_XA_AGC_CORE1, (v32 & ~OFDM0_X_AGC_CORE1_IGI_MASK) | 0x1E);

    /* rtl8xxxu_add_interface, a station on port 0. */
    stop_tx_beacon(d);
    v8 = r8(d, REG_BEACON_CTRL);
    w8(d, REG_BEACON_CTRL, v8 | BEACON_ATIM | BEACON_FUNCTION_ENABLE
                           | BEACON_DISABLE_TSF_UPDATE);
    v8 = r8(d, REG_MSR);                           /* rtl8xxxu_set_linktype */
    w8(d, REG_MSR, (uint8_t)((v8 & 0x0C) | MSR_LINKTYPE_STATION));
    for (unsigned i = 0; i < 6; i++)               /* rtl8xxxu_set_mac */
        w8(d, (uint16_t)(REG_MACID + i), d->mac[i]);

    set_filter(d, true);                           /* ready to scan */
    r = stage_end(d, RTL_OK);
    if (r == RTL_OK)
        d->stage = RTL_STAGE_RUNNING;
    return r;
}

/*--------------------------------------------------------- once running */

/* A call made on a radio that is not up, or that has failed. */
static int running(struct rtl_dev *d)
{
    if (d->stage != RTL_STAGE_RUNNING || d->io_failed)
        return RTL_ERR_SHORT;
    return RTL_OK;
}

int rtl_dev_tune(struct rtl_dev *d, unsigned channel)
{
    uint8_t opmode;
    uint32_t v32;

    if (running(d) != RTL_OK)
        return RTL_ERR_SHORT;
    if (!rtl_channel_valid(channel))
        return RTL_ERR_MALFORMED;

    set_tx_power(d, channel);

    /* rtl8188eu_config_channel (8188e.c), NL80211_CHAN_WIDTH_20 */
    opmode = r8(d, REG_BW_OPMODE);
    (void)r32(d, REG_RESPONSE_RATE_SET);           /* read as Linux does; used at 40 MHz */
    w8(d, REG_BW_OPMODE, opmode | BIT(2));         /* BW_OPMODE_20MHZ */
    v32 = r32(d, REG_FPGA0_RF_MODE);
    w32(d, REG_FPGA0_RF_MODE, v32 & ~FPGA_RF_MODE);
    v32 = r32(d, REG_FPGA1_RF_MODE);
    w32(d, REG_FPGA1_RF_MODE, v32 & ~FPGA_RF_MODE);

    v32 = rf_read(d, RF6052_REG_MODE_AG);
    rf_write(d, RF6052_REG_MODE_AG, rtl_rf_channel(v32, channel));
    v32 = rf_read(d, RF6052_REG_MODE_AG);
    rf_write(d, RF6052_REG_MODE_AG, rtl_rf_bw20(v32));

    if (d->io_failed)
        return RTL_ERR_SHORT;
    d->channel = channel;
    return RTL_OK;
}

/*
 * rtl8xxxu_gen2_h2c_cmd: a command to the firmware through the next of
 * its four mailboxes, once the chip says that one is free.
 */
static int h2c(struct rtl_dev *d, const uint8_t *cmd, unsigned len)
{
    unsigned mbox = d->next_mbox;
    int retry = 100;
    bool free_box = false;

    do {
        uint8_t v8 = r8(d, REG_HMTFR);
        if (d->io_failed)
            return RTL_ERR_SHORT;
        if (!(v8 & BIT(mbox))) {
            free_box = true;
            break;
        }
    } while (retry--);
    if (!free_box)
        return RTL_ERR_SHORT;                      /* "Mailbox busy" */

    if (len > 4)
        w32(d, (uint16_t)(REG_HMBOX_EXT0_8723B + mbox * 4), get_le32(cmd + 4));
    w32(d, (uint16_t)(REG_HMBOX_0 + mbox * 4), get_le32(cmd));
    d->next_mbox = (mbox + 1) % H2C_MAX_MBOX;
    return d->io_failed ? RTL_ERR_SHORT : RTL_OK;
}

/* rtl8xxxu_gen2_report_connect, as the 8188E's fileops name it: the
 * media status report, macid 0, the access point's role. */
static int report_connect(struct rtl_dev *d, bool connect)
{
    uint8_t cmd[8] = { 0 };

    cmd[0] = H2C_8723B_MEDIA_STATUS_RPT;
    cmd[1] = (uint8_t)((connect ? BIT(0) : 0) | ((H2C_MACID_ROLE_AP << 4) & 0xF0));
    cmd[2] = 0;                                    /* macid */
    return h2c(d, cmd, 4);                         /* sizeof media_status_rpt */
}

int rtl_dev_join(struct rtl_dev *d, const uint8_t bssid[6], uint16_t aid)
{
    uint8_t v8;

    if (running(d) != RTL_OK)
        return RTL_ERR_SHORT;

    for (unsigned i = 0; i < 6; i++)               /* rtl8xxxu_set_bssid */
        w8(d, (uint16_t)(REG_BSSID + i), bssid[i]);

    v8 = r8(d, REG_MSR);                           /* BSS_CHANGED_ASSOC */
    w8(d, REG_MSR, (uint8_t)((v8 & 0x0C) | MSR_LINKTYPE_STATION));
    /* The 8188E's rate mask goes to its software rate adaptation, which is
     * not here yet: frames go at the rate the caller puts in `opts`. */
    w8(d, REG_BCN_MAX_ERR, 0xFF);
    stop_tx_beacon(d);
    w16(d, REG_BCN_PSR_RPT, (uint16_t)(0xC000 | (aid & 0x3FFF)));   /* "joinbss" */
    if (report_connect(d, true) != RTL_OK)
        return RTL_ERR_SHORT;

    set_filter(d, false);
    if (d->io_failed)
        return RTL_ERR_SHORT;
    d->joined = true;
    return RTL_OK;
}

int rtl_dev_leave(struct rtl_dev *d)
{
    uint8_t v8;

    if (running(d) != RTL_OK)
        return RTL_ERR_SHORT;

    v8 = r8(d, REG_MSR);
    w8(d, REG_MSR, (uint8_t)((v8 & 0x0C) | MSR_LINKTYPE_STATION));
    v8 = r8(d, REG_BEACON_CTRL);
    w8(d, REG_BEACON_CTRL, v8 | BEACON_DISABLE_TSF_UPDATE);
    if (report_connect(d, false) != RTL_OK)
        return RTL_ERR_SHORT;
    if (rtl_dev_clear_keys(d) != RTL_OK)
        return RTL_ERR_SHORT;
    set_filter(d, true);
    d->joined = false;
    return d->io_failed ? RTL_ERR_SHORT : RTL_OK;
}

/* The security configuration `rtl8xxxu_set_key` writes before either
 * command. */
static void security_on(struct rtl_dev *d)
{
    uint16_t v16 = r16(d, REG_CR);

    w16(d, REG_CR, v16 | CR_SECURITY_ENABLE);
    w8(d, REG_SECURITY_CFG, SEC_CFG_TX_SEC_ENABLE | SEC_CFG_TXBC_USE_DEFKEY
                            | SEC_CFG_RX_SEC_ENABLE | SEC_CFG_RXBC_USE_DEFKEY
                            | SEC_CFG_TX_USE_DEFKEY | SEC_CFG_RX_USE_DEFKEY);
}

int rtl_dev_set_key(struct rtl_dev *d, bool pairwise, unsigned key_index,
                    const uint8_t addr[6], unsigned cipher,
                    const uint8_t *key, unsigned key_bytes)
{
    struct rtl_cam_write cam[6];
    uint8_t padded[16] = { 0 };
    unsigned slot;
    int r;

    if (running(d) != RTL_OK)
        return RTL_ERR_SHORT;
    if (key_bytes > sizeof(padded))
        return RTL_ERR_TOO_BIG;
    memcpy(padded, key, key_bytes);

    /* rtl8xxxu_get_free_sec_cam */
    for (slot = 0; slot < RTL_CAM_SLOTS; slot++)
        if (!(d->cam_used & BIT(slot)))
            break;
    if (slot == RTL_CAM_SLOTS)
        return RTL_ERR_TOO_BIG;

    r = rtl_cam_entry(slot, cipher, key_index, pairwise, addr, padded, cam);
    if (r != RTL_OK)
        return r;

    security_on(d);
    /* rtl8xxxu_cam_write */
    for (unsigned i = 0; i < 6; i++) {
        w32(d, REG_CAM_WRITE, cam[i].data);
        w32(d, REG_CAM_CMD, cam[i].cmd);
        pause_us(d, 100);
    }
    if (d->io_failed)
        return RTL_ERR_SHORT;
    d->cam_used |= BIT(slot);
    return (int)slot;
}

int rtl_dev_clear_keys(struct rtl_dev *d)
{
    if (running(d) != RTL_OK)
        return RTL_ERR_SHORT;
    if (d->cam_used == 0)
        return RTL_OK;

    security_on(d);
    for (unsigned slot = 0; slot < RTL_CAM_SLOTS; slot++) {
        if (!(d->cam_used & BIT(slot)))
            continue;
        /* DISABLE_KEY: the slot's first word zeroed, which clears its
         * valid bit. */
        w32(d, REG_CAM_WRITE, 0x00000000u);
        w32(d, REG_CAM_CMD, CAM_CMD_POLLING | CAM_CMD_WRITE | slot << CAM_CMD_KEY_SHIFT);
        d->cam_used &= ~BIT(slot);
    }
    return d->io_failed ? RTL_ERR_SHORT : RTL_OK;
}

int rtl_dev_frame_out(const struct rtl_dev *d, const uint8_t *frame, size_t frame_bytes,
                      const struct rtl_tx_opts *opts, uint8_t *out, size_t cap,
                      size_t *bytes, unsigned *endpoint)
{
    unsigned queue;
    int n;

    *bytes = 0;
    *endpoint = 0;
    n = rtl_build_tx_desc(d->info.chip, frame, frame_bytes, opts, out, cap);
    if (n < 0)
        return n;
    if (cap - (size_t)n < frame_bytes)
        return RTL_ERR_SHORT;
    memcpy(out + n, frame, frame_bytes);
    *bytes = (size_t)n + frame_bytes;

    /* The queue the descriptor names, word 1 bits 8-12. */
    queue = (get_le32(out + 4) >> 8) & 0x1Fu;
    *endpoint = rtl_queue_endpoint(&d->queues, queue);
    return RTL_OK;
}

/*------------------------------------------------------------ stopping */

/* rtl8188eu_active_to_lps (8188e.c) */
static void active_to_lps(struct rtl_dev *d)
{
    uint8_t v8;
    uint16_t v16;
    int retry = 100;

    w8(d, REG_TXPAUSE, 0x7F);
    do {                                           /* no TX pending */
        if (r32(d, REG_SCH_TX_CMD) == 0 || d->io_failed)
            break;
    } while (retry--);

    v8 = r8(d, REG_SYS_FUNC);                      /* CCK and OFDM off */
    w8(d, REG_SYS_FUNC, v8 & (uint8_t)~SYS_FUNC_BBRSTB);
    pause_us(d, 2);

    v16 = r16(d, REG_CR);                          /* reset MAC TRX */
    v16 |= 0xFF;
    v16 &= (uint16_t)~(CR_MAC_TX_ENABLE | CR_MAC_RX_ENABLE | CR_SECURITY_ENABLE);
    w16(d, REG_CR, v16);

    v8 = r8(d, REG_DUAL_TSF_RST);
    w8(d, REG_DUAL_TSF_RST, v8 | DUAL_TSF_TX_OK);
}

/* rtl8xxxu_firmware_self_reset */
static void firmware_self_reset(struct rtl_dev *d)
{
    int i;

    w8(d, REG_HMTFR + 3, 0x20);
    for (i = 100; i > 0; i--) {
        if (!(r16(d, REG_SYS_FUNC) & SYS_FUNC_CPU_ENABLE) || d->io_failed)
            break;
        pause_us(d, 50);
    }
    if (!i) {
        uint16_t v16 = r16(d, REG_SYS_FUNC);
        w16(d, REG_SYS_FUNC, v16 & (uint16_t)~SYS_FUNC_CPU_ENABLE);
    }
}

void rtl_dev_stop(struct rtl_dev *d)
{
    uint8_t v8;
    uint16_t v16;
    uint32_t v32;

    /* rtl8xxxu_stop: nothing sent, nothing let through ... */
    w8(d, REG_TXPAUSE, 0xFF);
    w16(d, REG_RXFLTMAP0, 0x0000);
    w16(d, REG_RXFLTMAP2, 0x0000);
    /* ... and rtl8188e_disable_rf (8188e.c), whose active_to_emu is the
     * same three writes power-off makes again below. */
    v32 = r32(d, REG_OFDM0_TRX_PATH_ENABLE);
    w32(d, REG_OFDM0_TRX_PATH_ENABLE, v32 & ~OFDM_RF_PATH_TX_MASK);
    rf_write(d, RF6052_REG_AC, 0);
    v8 = r8(d, REG_RF_CTRL);
    w8(d, REG_RF_CTRL, v8 & (uint8_t)~RF_ENABLE);
    v8 = r8(d, REG_LPLDO_CTRL);
    w8(d, REG_LPLDO_CTRL, v8 | BIT(4));

    /* rtl8188eu_power_off (8188e.c). `rtl8xxxu_flush_fifo` waits for the
     * receive FIFO to drain; nothing is receiving by now. */
    v8 = r8(d, REG_TX_REPORT_CTRL);
    w8(d, REG_TX_REPORT_CTRL, v8 & (uint8_t)~TX_REPORT_CTRL_TIMER_ENABLE);
    w8(d, REG_RF_CTRL, 0x00);
    active_to_lps(d);

    if (r8(d, REG_MCU_FW_DL) & MCU_FW_RAM_SEL)
        firmware_self_reset(d);
    v16 = r16(d, REG_SYS_FUNC);                    /* reset the MCU */
    w16(d, REG_SYS_FUNC, v16 & (uint16_t)~SYS_FUNC_CPU_ENABLE);
    w8(d, REG_MCU_FW_DL, 0x00);

    v8 = r8(d, REG_32K_CTRL);
    w8(d, REG_32K_CTRL, v8 & (uint8_t)~BIT(0));

    /* rtl8188eu_active_to_emu */
    v8 = r8(d, REG_RF_CTRL);
    w8(d, REG_RF_CTRL, v8 & (uint8_t)~RF_ENABLE);
    v8 = r8(d, REG_LPLDO_CTRL);
    w8(d, REG_LPLDO_CTRL, v8 | BIT(4));

    /* rtl8188eu_emu_to_disabled */
    v32 = r32(d, REG_AFE_XTAL_CTRL);
    w32(d, REG_AFE_XTAL_CTRL, v32 | BIT(23));
    v16 = r16(d, REG_APS_FSMCO);
    v16 = (uint16_t)((v16 & ~APS_FSMCO_PCIE) | APS_FSMCO_HW_SUSPEND);
    w16(d, REG_APS_FSMCO, v16);
    w8(d, REG_APS_FSMCO + 3, 0x00);
    v8 = r8(d, REG_GPIO_MUXCFG + 1);
    w8(d, REG_GPIO_MUXCFG + 1, v8 & (uint8_t)~BIT(4));
    v8 = r8(d, REG_USB_SUSPEND);
    w8(d, REG_USB_SUSPEND, v8 | BIT(4));

    v8 = r8(d, REG_RSV_CTRL + 1);                  /* reset the MCU's IO wrapper */
    w8(d, REG_RSV_CTRL + 1, v8 & (uint8_t)~BIT(3));
    v8 = r8(d, REG_RSV_CTRL + 1);
    w8(d, REG_RSV_CTRL + 1, v8 | BIT(3));

    v8 = r8(d, REG_GPIO_PIN_CTRL);                 /* "GPIO_IN" to "GPIO_OUT" */
    w8(d, REG_GPIO_PIN_CTRL + 1, v8);
    w8(d, REG_GPIO_PIN_CTRL + 2, 0xFF);
    v8 = r8(d, REG_GPIO_IO_SEL);
    w8(d, REG_GPIO_IO_SEL, (uint8_t)(v8 << 4));
    v8 = r8(d, REG_GPIO_IO_SEL + 1);
    w8(d, REG_GPIO_IO_SEL + 1, v8 | 0x0F);

    w32(d, REG_PAD_CTRL1, 0x00080808u);            /* LNA, TRSW, EX_PA as outputs */
    w8(d, REG_RSV_CTRL, 0x00);
    w32(d, REG_GPIO_MUXCFG, 0x00000000u);

    d->stage = RTL_STAGE_NONE;
    d->joined = false;
    d->channel = 0;
    d->cam_used = 0;
}

/*----------------------------------------------------------- in steps */

/*
 * The stepper (`rtl8xxxu.h` says what and why): a bus that stands between
 * the bring-up and the real one, answering from the journal what has been
 * answered before and sending the rest, a step's worth at a time.
 *
 * A journal entry's tag: its kind in bits 30-31, whether the transfer
 * failed in bit 29, its length in 16-23 and its register in 0-15. A pause
 * is a kind of its own, with its length in microseconds as the value.
 */
#define J_READ      (1u << 30)
#define J_WRITE     (2u << 30)
#define J_PAUSE     (3u << 30)
#define J_FAILED    (1u << 29)
#define J_TAG(kind, len, addr) ((kind) | ((uint32_t)(len) & 0xFFu) << 16 | (addr))

static uint64_t s_now(struct rtl_stepper *s)
{
    return s->bus.now_us != NULL ? s->bus.now_us(s->bus.ctx) : s->now;
}

/* This run sends nothing more; the step ends, to come back at `wake`. */
static void s_suspend(struct rtl_stepper *s, uint64_t wake)
{
    s->suspended = true;
    s->wake = wake;
}

/* The next entry, as this run asks for it: false - and the run stopped -
 * if it is not the one the journal holds. */
static bool s_replay(struct rtl_stepper *s, uint32_t tag, uint32_t value,
                     const struct rtl_journal **out)
{
    const struct rtl_journal *e = &s->journal[s->at++];

    s->replayed++;
    if ((e->tag & ~J_FAILED) != tag || ((tag & J_PAUSE) == J_PAUSE && e->value != value)) {
        s->diverged = true;
        s_suspend(s, 0);
        return false;
    }
    *out = e;
    return true;
}

/* Whether a transfer may be sent in this step, and room to journal it. */
static bool s_may_send(struct rtl_stepper *s)
{
    if (s->done == s->cap) {
        s->full = true;
        s_suspend(s, 0);
        return false;
    }
    if (s->sent >= RTL_STEP_TRANSFERS
        || (s->sent > 0 && s_now(s) - s->step_began >= RTL_STEP_US)) {
        s_suspend(s, s_now(s));
        return false;
    }
    return true;
}

/* A transfer sent: journalled, and its end the mark pauses count from. */
static void s_sent(struct rtl_stepper *s, uint32_t tag, int r, uint32_t value)
{
    s->journal[s->done].tag = tag | (r < 0 ? J_FAILED : 0u);
    s->journal[s->done].value = value;
    s->done++;
    s->at++;
    s->sent++;
    s->mark = s_now(s);
}

static int s_read(void *ctx, uint16_t addr, uint8_t *buf, unsigned length)
{
    struct rtl_stepper *s = ctx;
    uint32_t tag = J_TAG(J_READ, length, addr), value = 0;
    const struct rtl_journal *e;
    int r;

    if (s->suspended || length == 0 || length > 4)
        return -1;
    if (s->at < s->done) {
        if (!s_replay(s, tag, 0, &e) || (e->tag & J_FAILED))
            return -1;
        for (unsigned i = 0; i < length; i++)
            buf[i] = (uint8_t)(e->value >> (8 * i));
        return 0;
    }
    if (!s_may_send(s))
        return -1;
    r = s->bus.read(s->bus.ctx, addr, buf, length);
    if (r == 0)
        for (unsigned i = 0; i < length; i++)
            value |= (uint32_t)buf[i] << (8 * i);
    s_sent(s, tag, r, value);
    return r < 0 ? -1 : 0;
}

static int s_write(void *ctx, uint16_t addr, const uint8_t *buf, unsigned length)
{
    struct rtl_stepper *s = ctx;
    uint32_t tag = J_TAG(J_WRITE, length, addr);
    const struct rtl_journal *e;
    int r;

    if (s->suspended || length == 0 || length > RTL_REG_MAX)
        return -1;
    if (s->at < s->done)
        return s_replay(s, tag, 0, &e) && !(e->tag & J_FAILED) ? 0 : -1;
    if (!s_may_send(s))
        return -1;
    r = s->bus.write(s->bus.ctx, addr, buf, length);
    s_sent(s, tag, r, 0);
    return r < 0 ? -1 : 0;
}

/*
 * A pause: counted from when the entry before it ended, and over when the
 * time has come - at once, usually, for the microseconds after a register
 * write. One whose time has not come ends the step with it; the run goes
 * on past it in the first step that arrives after. Nothing waits here.
 */
static void s_pause(void *ctx, unsigned us)
{
    struct rtl_stepper *s = ctx;
    const struct rtl_journal *e;
    uint64_t now;

    if (s->suspended)
        return;
    if (s->at < s->done) {
        (void)s_replay(s, J_TAG(J_PAUSE, 0, 0), us, &e);
        return;
    }
    if (s->done == s->cap) {
        s->full = true;
        s_suspend(s, 0);
        return;
    }
    if (!s->pausing) {
        s->pausing = true;
        s->pause_end = s->mark + us;
    }
    now = s_now(s);
    if (now < s->pause_end) {
        s->waited_us += s->pause_end - now;
        s_suspend(s, s->pause_end);
        return;
    }
    s->journal[s->done].tag = J_TAG(J_PAUSE, 0, 0);
    s->journal[s->done].value = us;
    s->done++;
    s->at++;
    s->mark = s->pause_end;
    s->pausing = false;
}

static void s_begin(struct rtl_stepper *s, struct rtl_dev *d,
                    struct rtl_journal *journal, unsigned cap, uint64_t now_us)
{
    s->dev = d;
    s->before = *d;
    s->journal = journal;
    s->cap = cap;
    s->done = 0;
    s->now = now_us;
    s->mark = now_us;
    s->wake = 0;
    s->result = RTL_MORE;
}

void rtl_stepper_begin(struct rtl_stepper *s, struct rtl_dev *d,
                       const struct rtl_bus *bus, uint16_t vendor,
                       uint16_t product, unsigned out_eps,
                       const uint8_t *fw, size_t fw_bytes,
                       struct rtl_journal *journal, unsigned cap,
                       uint64_t now_us)
{
    memset(s, 0, sizeof(*s));
    s->bus = *bus;
    s->task = RTL_TASK_BRINGUP;
    s->vendor = vendor;
    s->product = product;
    s->out_eps = out_eps;
    s->fw = fw;
    s->fw_bytes = fw_bytes;
    s_begin(s, d, journal, cap, now_us);
}

void rtl_stepper_firmware(struct rtl_stepper *s, const uint8_t *fw,
                          size_t fw_bytes)
{
    if (s->task != RTL_TASK_BRINGUP || s->fw != NULL || s->result != RTL_OK)
        return;
    s->fw = fw;
    s->fw_bytes = fw_bytes;
    s->result = RTL_MORE;
    s->wake = 0;
}

void rtl_stepper_tune(struct rtl_stepper *s, struct rtl_dev *d,
                      unsigned channel, struct rtl_journal *journal,
                      unsigned cap, uint64_t now_us)
{
    memset(s, 0, sizeof(*s));
    s->bus = d->bus;
    s->task = RTL_TASK_TUNE;
    s->channel = channel;
    s_begin(s, d, journal, cap, now_us);
}

void rtl_stepper_join(struct rtl_stepper *s, struct rtl_dev *d,
                      const uint8_t bssid[6], uint16_t aid,
                      struct rtl_journal *journal, unsigned cap, uint64_t now_us)
{
    memset(s, 0, sizeof(*s));
    s->bus = d->bus;
    s->task = RTL_TASK_JOIN;
    memcpy(s->addr, bssid, 6);
    s->aid = aid;
    s_begin(s, d, journal, cap, now_us);
}

void rtl_stepper_leave(struct rtl_stepper *s, struct rtl_dev *d,
                       struct rtl_journal *journal, unsigned cap, uint64_t now_us)
{
    memset(s, 0, sizeof(*s));
    s->bus = d->bus;
    s->task = RTL_TASK_LEAVE;
    s_begin(s, d, journal, cap, now_us);
}

void rtl_stepper_key(struct rtl_stepper *s, struct rtl_dev *d, bool pairwise,
                     unsigned key_index, const uint8_t addr[6], unsigned cipher,
                     const uint8_t *key, unsigned key_bytes,
                     struct rtl_journal *journal, unsigned cap, uint64_t now_us)
{
    memset(s, 0, sizeof(*s));
    s->bus = d->bus;
    s->task = RTL_TASK_KEY;
    s->pairwise = pairwise;
    s->key_index = key_index;
    memcpy(s->addr, addr, 6);
    s->cipher = cipher;
    /* A key too long is refused by `rtl_dev_set_key` as it would be whole;
     * only what fits is kept to be refused with. */
    s->key_bytes = key_bytes;
    memcpy(s->key, key, key_bytes < sizeof(s->key) ? key_bytes : sizeof(s->key));
    s->slot = -1;
    s_begin(s, d, journal, cap, now_us);
}

int rtl_stepper_step(struct rtl_stepper *s, uint64_t now_us, uint64_t *wake_us)
{
    struct rtl_bus through = { s, s_read, s_write, s_pause, NULL };
    struct rtl_dev *d = s->dev;
    unsigned sent;
    int r;

    if (s->result != RTL_MORE)
        return s->result;
    if (now_us < s->wake) {
        *wake_us = s->wake;
        return RTL_MORE;
    }

    /* The run again from its first line, on the device as it began. */
    s->now = now_us;
    s->step_began = s_now(s);
    s->at = 0;
    s->sent = 0;
    s->suspended = false;
    *d = s->before;
    d->bus = through;

    if (s->task == RTL_TASK_TUNE) {
        r = rtl_dev_tune(d, s->channel);
    } else if (s->task == RTL_TASK_JOIN) {
        r = rtl_dev_join(d, s->addr, s->aid);
    } else if (s->task == RTL_TASK_LEAVE) {
        r = rtl_dev_leave(d);
    } else if (s->task == RTL_TASK_KEY) {
        r = rtl_dev_set_key(d, s->pairwise, s->key_index, s->addr, s->cipher,
                            s->key, s->key_bytes);
    } else {
        r = probe(d, &through, s->vendor, s->product, s->out_eps);
        if (r == RTL_OK && s->fw != NULL)
            r = start(d, s->fw, s->fw_bytes);
    }

    sent = s->sent;
    s->steps++;
    if (sent > s->most_sent)
        s->most_sent = sent;
    d->bus = s->bus;

    if (s->diverged)
        r = RTL_ERR_REPLAY;
    else if (s->full)
        r = RTL_ERR_TOO_BIG;
    else if (s->suspended) {
        *wake_us = s->wake;
        return RTL_MORE;
    }

    /* A key's answer is the slot it took, which is not RTL_MORE's 1 or any
     * other step's answer: kept beside it, and the task ends RTL_OK. */
    if (s->task == RTL_TASK_KEY) {
        if (r >= 0) {
            s->slot = r;
            r = RTL_OK;
        }
        memset(s->key, 0, sizeof(s->key));
    }

    /* Ended. A probe that ended RTL_OK keeps its journal, and
     * `rtl_stepper_firmware`'s first step answers the probe from it. */
    s->result = r;
    *wake_us = now_us;
    return r;
}
