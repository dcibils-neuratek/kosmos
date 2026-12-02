/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Intel's Wi-Fi 6 radios in bytes: the device table and the firmware file
 * (`iwx_decode.h`, `docs/wifi.md` W8).
 */

#include <stdio.h>
#include <string.h>

#include "iwx_decode.h"

#include "../../include/bytes.h"

/*------------------------------------------------------------------ chips */

/* `iwx_attach`: "In the 8000 HW family the format of the 4 bytes of
 * CSR_HW_REV have changed ... we'll store it in the old format." */
uint32_t iwx_hw_rev(uint32_t csr_hw_rev)
{
    uint32_t step = ((csr_hw_rev << 2) & 0xCu) >> 2;    /* IWX_CSR_HW_REV_STEP */

    return (csr_hw_rev & 0xFFF0u) | (step << 2);
}

#define RF_TYPE(rf_id)   (((rf_id) & 0x0FFF000u) >> 12) /* IWX_CSR_HW_RFID_TYPE */
#define RF_TYPE_JF2      0x105u
#define RF_TYPE_JF1      0x108u

#define FW_CC_A          "intel/iwlwifi/iwlwifi-cc-a0-77.ucode"
#define FW_QU_B_HR_B     "intel/iwlwifi/iwlwifi-Qu-b0-hr-b0-77.ucode"
#define FW_QU_C_HR_B     "intel/iwlwifi/iwlwifi-Qu-c0-hr-b0-77.ucode"
#define FW_QUZ_A_HR_B    "intel/iwlwifi/iwlwifi-QuZ-a0-hr-b0-77.ucode"
#define FW_QUZ_A_JF_B    "intel/iwlwifi/iwlwifi-QuZ-a0-jf-b0-77.ucode"

static void integrated(struct iwx_device *d, uint32_t delay, uint32_t xtal,
                       bool low)
{
    d->family = IWX_FAMILY_22000;
    d->integrated = true;
    d->ltr_delay = delay;
    d->xtal_latency = xtal;
    d->low_latency_xtal = low;
}

/* The AX201s on a 22500_3, _4, _6, _7 or _8: which Qu the revision is. */
static const char *qu_firmware(uint32_t hw_rev)
{
    if (hw_rev == IWX_HW_REV_QU_C0) {
        return FW_QU_C_HR_B;
    }
    if (hw_rev == IWX_HW_REV_QUZ) {
        return FW_QUZ_A_HR_B;
    }
    return FW_QU_B_HR_B;
}

bool iwx_device_find(uint16_t pci_device, uint32_t hw_rev, uint32_t rf_id,
                     struct iwx_device *out)
{
    memset(out, 0, sizeof(*out));
    out->pci_device = pci_device;
    out->firmware = "";
    out->model = "AX201";

    switch (pci_device) {
    case 0x2723:                            /* WL_22500_1, AX200 */
        out->model = "AX200";
        out->family = IWX_FAMILY_22000;
        out->firmware = FW_CC_A;
        return true;

    case 0x02F0:                            /* WL_22500_2 */
    case 0x06F0:                            /* WL_22500_5 */
        /* "These devices should be QuZ only." */
        if (hw_rev != IWX_HW_REV_QUZ) {
            return true;                    /* known, and refused */
        }
        integrated(out, IWX_LTR_DELAY_200, 500, false);
        out->firmware = FW_QUZ_A_HR_B;
        return true;

    case 0xA0F0:                            /* WL_22500_3: Tiger Lake's */
        integrated(out, IWX_LTR_DELAY_200, 500, false);
        if (hw_rev == IWX_HW_REV_QUZ &&
            (RF_TYPE(rf_id) == RF_TYPE_JF1 || RF_TYPE(rf_id) == RF_TYPE_JF2)) {
            out->model = "9462";
            out->firmware = FW_QUZ_A_JF_B;
        } else {
            out->firmware = qu_firmware(hw_rev);
        }
        return true;

    case 0x34F0:                            /* WL_22500_4 */
    case 0x3DF0:                            /* WL_22500_7 */
    case 0x4DF0:                            /* WL_22500_8 */
        integrated(out, IWX_LTR_DELAY_1820, 1820, false);
        out->firmware = qu_firmware(hw_rev);
        return true;

    case 0x43F0:                            /* WL_22500_6 */
        integrated(out, IWX_LTR_DELAY_2500, 12000, true);
        out->firmware = qu_firmware(hw_rev);
        return true;

    case 0x2725: case 0x2726: case 0x51F0: case 0x51F1: case 0x54F0:
    case 0x7740: case 0x7A70: case 0x7AF0: case 0x7E40: case 0x7F70:
        out->model = "AX210";
        out->family = IWX_FAMILY_AX210;
        return true;

    default:
        return false;
    }
}

/*---------------------------------------------------------- the firmware */

/* The TLVs `iwx_read_firmware` takes; anything else it refuses, and so is
 * it refused here. */
#define TLV_PROBE_MAX_LEN       6u
#define TLV_PAN                 7u
#define TLV_FLAGS               18u
#define TLV_SEC_RT              19u
#define TLV_SEC_INIT            20u
#define TLV_SEC_WOWLAN          21u
#define TLV_DEF_CALIB           22u
#define TLV_PHY_SKU             23u
#define TLV_NUM_OF_CPU          27u
#define TLV_CSCHEME             28u
#define TLV_API_CHANGES_SET     29u
#define TLV_ENABLED_CAPA        30u
#define TLV_N_SCAN_CHANNELS     31u
#define TLV_PAGING              32u
#define TLV_SEC_RT_USNIFFER     34u
#define TLV_SDIO_ADMA_ADDR      35u
#define TLV_FW_VERSION          36u
#define TLV_FW_DBG_DEST         38u
#define TLV_FW_DBG_CONF         39u
#define TLV_CMD_VERSIONS        48u
#define TLV_FW_GSCAN_CAPA       50u
#define TLV_FW_MEM_SEG          51u
#define TLV_IML                 52u
#define TLV_UMAC_DEBUG_ADDRS    54u
#define TLV_LMAC_DEBUG_ADDRS    55u
#define TLV_FW_RECOVERY_INFO    57u
#define TLV_HW_TYPE             58u     /* "undocumented ... iwx-cc-a0-46" */
#define TLV_FW_FSEQ_VERSION     60u
#define TLV_PHY_INTEGRATION     61u
#define TLV_PNVM_DATA           74u
#define TLV_SEC_TABLE_ADDR      66u
#define TLV_D3_KEK_KCK_ADDR     67u
#define TLV_CURRENT_PC          68u
#define TLV_FW_NUM_STATIONS     0x100u
#define TLV_UNDOCUMENTED_101    0x101u
#define TLV_FW_NUM_BEACONS      0x102u
#define TLV_DEBUG_FIRST         0x1000005u  /* IWX_UCODE_TLV_TYPE_DEBUG_INFO */
#define TLV_DEBUG_LAST          0x100000Au  /* ..._CONF_SET */

#define ADDR_CACHE_CONTROL      0xC0000000u /* IWX_FW_ADDR_CACHE_CONTROL */

static bool ignored(uint32_t type)
{
    switch (type) {
    case TLV_PAN: case TLV_DEF_CALIB: case TLV_CSCHEME:
    case TLV_SDIO_ADMA_ADDR: case TLV_FW_GSCAN_CAPA: case TLV_SEC_INIT:
    case TLV_SEC_WOWLAN: case TLV_SEC_RT_USNIFFER: case TLV_FW_DBG_DEST:
    case TLV_FW_DBG_CONF: case TLV_FW_MEM_SEG: case TLV_FW_RECOVERY_INFO:
    case TLV_HW_TYPE: case TLV_FW_FSEQ_VERSION: case TLV_PHY_INTEGRATION:
    case TLV_PNVM_DATA: case TLV_SEC_TABLE_ADDR: case TLV_D3_KEK_KCK_ADDR:
    case TLV_CURRENT_PC: case TLV_FW_NUM_STATIONS: case TLV_FW_NUM_BEACONS:
    case TLV_UNDOCUMENTED_101:
    /* The other undocumented ones `iwx` names, by the image it found them
     * in: cc-a0-46 and -48, cc-a0-67, ty-a0-gf-a0-77, bz-a0-gf-a0-92. */
    case 0x1000000u: case 0x1000002u: case 0x1000003u: case 0x1000004u:
    case 0x100000Bu: case 0x100000Cu: case 65u: case 69u: case 1092u:
        return true;
    default:
        return type >= TLV_DEBUG_FIRST && type <= TLV_DEBUG_LAST;
    }
}

static int word(const uint8_t *data, uint32_t length, uint32_t *out)
{
    if (length != 4u) {
        return IWX_ERR_MALFORMED;
    }
    *out = get_le32(data);
    return IWX_OK;
}

static void set_bits(uint8_t *bits, unsigned room, uint32_t index,
                     uint32_t mask)
{
    unsigned i;

    for (i = 0; i < 32u; i++) {
        unsigned bit = index * 32u + i;

        if ((mask & (1u << i)) != 0 && bit < room) {
            bits[bit / 8u] |= (uint8_t)(1u << (bit % 8u));
        }
    }
}

/* `iwx_get_num_sections`: from `start` up to a separator or the end. */
static unsigned run_of(const struct iwx_firmware *f, unsigned start)
{
    unsigned n = 0;

    while (start < f->count &&
           f->sections[start].offset != IWX_SEPARATOR_CPU1_CPU2 &&
           f->sections[start].offset != IWX_SEPARATOR_PAGING) {
        start++;
        n++;
    }
    return n;
}

static int one(struct iwx_firmware *f, uint32_t type, const uint8_t *data,
               uint32_t length)
{
    uint32_t value;
    int r;

    switch (type) {
    case TLV_SEC_RT:
        if (length < 4u) {
            return IWX_ERR_MALFORMED;
        }
        if (f->count >= IWX_SECTIONS_MAX) {
            return IWX_ERR_TOO_MANY;
        }
        f->sections[f->count].offset = get_le32(data);
        f->sections[f->count].data = data + 4;
        f->sections[f->count].length = length - 4u;
        f->count++;
        return IWX_OK;

    case TLV_PROBE_MAX_LEN:
        if ((r = word(data, length, &value)) != IWX_OK) {
            return r;
        }
        if (value > IWX_PROBE_MAX) {
            return IWX_ERR_MALFORMED;
        }
        f->probe_max = value;
        return IWX_OK;

    case TLV_FLAGS:
        /* "there can be many flags, but Linux driver parses only the
         * first one, and so do we" */
        if (length < 4u) {
            return IWX_ERR_MALFORMED;
        }
        f->flags = get_le32(data);
        return IWX_OK;

    case TLV_PHY_SKU:
        return word(data, length, &f->phy_sku);

    case TLV_NUM_OF_CPU:
        if ((r = word(data, length, &value)) != IWX_OK) {
            return r;
        }
        if (value < 1u || value > 2u) {
            return IWX_ERR_MALFORMED;
        }
        f->cpus = value;
        return IWX_OK;

    case TLV_API_CHANGES_SET:
    case TLV_ENABLED_CAPA: {
        bool api = type == TLV_API_CHANGES_SET;
        unsigned room = api ? IWX_API_BITS : IWX_CAPA_BITS;
        uint32_t index;

        if (length != 8u) {
            return IWX_ERR_MALFORMED;
        }
        index = get_le32(data);
        if (index >= (room + 31u) / 32u) {
            return IWX_ERR_MALFORMED;
        }
        set_bits(api ? f->api_bits : f->capa_bits, room, index,
                 get_le32(data + 4));
        return IWX_OK;
    }

    case TLV_N_SCAN_CHANNELS:
        if ((r = word(data, length, &value)) != IWX_OK) {
            return r;
        }
        if (value > IWX_SCAN_CHANNELS_MAX) {
            return IWX_ERR_MALFORMED;
        }
        f->scan_channels = value;
        return IWX_OK;

    case TLV_PAGING:
        return word(data, length, &f->paging_bytes);

    case TLV_FW_VERSION:
        if (length != 12u) {
            return IWX_ERR_MALFORMED;
        }
        f->major = get_le32(data);
        f->minor = get_le32(data + 4);
        f->api = get_le32(data + 8);
        return IWX_OK;

    case TLV_CMD_VERSIONS: {
        unsigned n = length / 4u, i;    /* a ragged tail is cut, as `iwx` */

        if (f->cmd_count != 0 || n > IWX_CMD_VERSIONS_MAX) {
            return IWX_ERR_MALFORMED;
        }
        for (i = 0; i < n; i++) {
            f->cmd_versions[i].cmd = data[i * 4u];
            f->cmd_versions[i].group = data[i * 4u + 1u];
            f->cmd_versions[i].version = data[i * 4u + 2u];
            f->cmd_versions[i].notif_version = data[i * 4u + 3u];
        }
        f->cmd_count = n;
        return IWX_OK;
    }

    case TLV_UMAC_DEBUG_ADDRS:
        /* struct iwx_umac_debug_addrs: error_info_addr first, of two */
        if (length != 8u) {
            return IWX_ERR_MALFORMED;
        }
        f->umac_error_table = get_le32(data) & ~ADDR_CACHE_CONTROL;
        return IWX_OK;

    case TLV_LMAC_DEBUG_ADDRS:
        /* struct iwx_lmac_debug_addrs, eight words, error_event_table_ptr
         * the first (UCODE_DEBUG_ADDRS_API_S_VER_2) */
        if (length != 32u) {
            return IWX_ERR_MALFORMED;
        }
        f->lmac_error_table = get_le32(data) & ~ADDR_CACHE_CONTROL;
        return IWX_OK;

    case TLV_IML:
        f->iml = data;
        f->iml_length = length;
        return IWX_OK;

    default:
        return ignored(type) ? IWX_OK : IWX_ERR_UNKNOWN;
    }
}

int iwx_firmware_read(const uint8_t *file, size_t length,
                      struct iwx_firmware *out)
{
    size_t at, left;
    uint32_t ver;
    int r;

    memset(out, 0, sizeof(*out));
    out->scan_channels = 40u;               /* IWX_DEFAULT_SCAN_CHANNELS */

    if (length < IWX_UCODE_HEADER) {
        return IWX_ERR_SHORT;
    }
    if (get_le32(file) != 0 || get_le32(file + 4) != IWX_TLV_UCODE_MAGIC) {
        return IWX_ERR_MAGIC;
    }

    memcpy(out->name, file + 8, 64);
    out->name[64] = '\0';
    ver = get_le32(file + 72);
    out->major = (ver >> 24) & 0xFFu;       /* IWX_UCODE_MAJOR */
    out->minor = (ver >> 16) & 0xFFu;
    out->api = (ver >> 8) & 0xFFu;
    out->build = get_le32(file + 76);

    at = IWX_UCODE_HEADER;
    left = length - at;
    while (left >= 8u) {
        uint32_t type = get_le32(file + at);
        uint32_t size = get_le32(file + at + 4);
        size_t padded;

        at += 8u;
        left -= 8u;
        if (size > left) {
            return IWX_ERR_SHORT;
        }
        if ((r = one(out, type, file + at, size)) != IWX_OK) {
            return r;
        }

        /* "ignore missing padding at end of firmware file" */
        padded = ((size_t)size + 3u) & ~(size_t)3u;
        if (padded > left) {
            break;
        }
        at += padded;
        left -= padded;
    }

    /* `iwx_init_fw_sec`: LMAC, a separator, UMAC, a separator, paging. */
    out->lmac = run_of(out, 0);
    out->umac_at = out->lmac + 1u;
    out->umac = run_of(out, out->umac_at);
    out->paging_at = out->lmac + out->umac + 2u;
    out->paging = run_of(out, out->paging_at);

    if (out->lmac == 0 || out->umac_at >= out->count ||
        out->sections[out->lmac].offset != IWX_SEPARATOR_CPU1_CPU2 ||
        out->umac == 0) {
        return IWX_ERR_SEPARATORS;
    }
    if (out->paging_at - 1u < out->count &&
        out->sections[out->paging_at - 1u].offset != IWX_SEPARATOR_PAGING) {
        return IWX_ERR_SEPARATORS;
    }
    return IWX_OK;
}

bool iwx_firmware_api(const struct iwx_firmware *f, unsigned bit)
{
    return bit < IWX_API_BITS &&
           (f->api_bits[bit / 8u] & (1u << (bit % 8u))) != 0;
}

bool iwx_firmware_capa(const struct iwx_firmware *f, unsigned bit)
{
    return bit < IWX_CAPA_BITS &&
           (f->capa_bits[bit / 8u] & (1u << (bit % 8u))) != 0;
}

unsigned iwx_firmware_cmd_version(const struct iwx_firmware *f,
                                  uint8_t group, uint8_t cmd)
{
    unsigned i;

    for (i = 0; i < f->cmd_count; i++) {
        if (f->cmd_versions[i].group == group && f->cmd_versions[i].cmd == cmd) {
            return f->cmd_versions[i].version;
        }
    }
    return 0;
}

unsigned iwx_firmware_notif_version(const struct iwx_firmware *f,
                                    uint8_t group, uint8_t cmd)
{
    unsigned i;

    for (i = 0; i < f->cmd_count; i++) {
        if (f->cmd_versions[i].group == group && f->cmd_versions[i].cmd == cmd) {
            return f->cmd_versions[i].notif_version;
        }
    }
    return 0;
}

/*----------------------------------------------------------- context info */

#define CTXT_TFD_FORMAT_LONG    (1u << 8)
#define CTXT_RB_CB_SIZE_POS     4u
#define CTXT_RB_SIZE_POS        9u
#define CTXT_RB_SIZE_4K         0x4u

/* `IWX_RX_QUEUE_CB_SIZE`: the exponent, fls(x) - 1. */
static unsigned exponent(unsigned x)
{
    unsigned n = 0;

    while (x > 1u) {
        x >>= 1;
        n++;
    }
    return n;
}

int iwx_context_info(const struct iwx_context_addrs *a,
                     uint8_t out[IWX_CONTEXT_INFO_BYTES])
{
    unsigned i;

    if (a->lmac_count > IWX_DRAM_ENTRIES || a->umac_count > IWX_DRAM_ENTRIES ||
        a->paging_count > IWX_DRAM_ENTRIES) {
        return IWX_ERR_TOO_MANY;
    }

    memset(out, 0, IWX_CONTEXT_INFO_BYTES);

    put_le16(out + 0, a->mac_id);                       /* version.mac_id */
    put_le16(out + 2, 0);                               /* version.version */
    put_le16(out + 4, IWX_CONTEXT_INFO_BYTES / 4u);     /* size, in words */

    put_le32(out + 8, CTXT_TFD_FORMAT_LONG |
                      exponent(IWX_RX_QUEUE_SIZE) << CTXT_RB_CB_SIZE_POS |
                      CTXT_RB_SIZE_4K << CTXT_RB_SIZE_POS);

    put_le64(out + 24, a->rx_free);
    put_le64(out + 32, a->rx_used);
    put_le64(out + 40, a->rx_status);

    put_le64(out + 48, a->cmd_queue);
    out[56] = (uint8_t)(exponent(IWX_TX_QUEUE_SIZE) - 3u);  /* TFD_QUEUE_CB_SIZE */

    for (i = 0; i < a->umac_count; i++) {
        put_le64(out + 192 + i * 8u, a->umac[i]);
    }
    for (i = 0; i < a->lmac_count; i++) {
        put_le64(out + 192 + 512 + i * 8u, a->lmac[i]);
    }
    for (i = 0; i < a->paging_count; i++) {
        put_le64(out + 192 + 1024 + i * 8u, a->paging[i]);
    }
    return IWX_OK;
}

void iwx_version_text(uint32_t major, uint32_t minor, uint32_t api,
                      char *out, size_t room)
{
    if (major >= 35u) {
        snprintf(out, room, "%u.%08x.%u", (unsigned)major, (unsigned)minor,
                 (unsigned)api);
    } else {
        snprintf(out, room, "%u.%u.%u", (unsigned)major, (unsigned)minor,
                 (unsigned)api);
    }
}

/*------------------------------------------------------ what comes back */

#define RX_FRAME_SIZE_MASK  0x00003fffu     /* IWX_FH_RSCSR_FRAME_SIZE_MSK */

bool iwx_rx_packet(const uint8_t *buffer, size_t room, size_t *offset,
                   struct iwx_rx_packet_view *out)
{
    size_t at = *offset;
    uint32_t len_n_flags, length;

    if (at + IWX_RX_HEADER > room) {
        return false;
    }

    len_n_flags = get_le32(buffer + at);
    out->code  = buffer[at + 4];
    out->group = buffer[at + 5];
    out->idx   = buffer[at + 6];
    out->qid   = buffer[at + 7];

    /* `iwx_rx_pkt_valid`: an empty header, the queue's top bit aside. */
    if (len_n_flags == IWX_RX_FRAME_INVALID ||
        ((out->qid & 0x7fu) == 0 && out->idx == 0 && out->code == 0 &&
         out->group == 0)) {
        return false;
    }

    /* The length counts the header; the first word is outside it. */
    length = len_n_flags & RX_FRAME_SIZE_MASK;

    if (length < 4u || at + 4u + length > room) {
        return false;
    }

    out->payload = buffer + at + IWX_RX_HEADER;
    out->payload_length = length - 4u;
    *offset = at + ((4u + length + IWX_RX_FRAME_ALIGN - 1u) &
                    ~(size_t)(IWX_RX_FRAME_ALIGN - 1u));
    return true;
}

/*
 * `struct iwx_alive_resp_v4` and after, counted by hand: status and flags,
 * two `iwx_lmac_alive`s of 48 bytes from 4 (major, minor, four bytes of
 * type, a timestamp, then eight words of debug addresses, the error table
 * first and the event log second), an `iwx_umac_alive` of 16 at 100
 * (major, minor, the error log's address), the SKU's three words at 116,
 * and the IMR's 16 bytes at 128.
 */
#define ALIVE_V4_BYTES  116u
#define ALIVE_V5_BYTES  128u
#define ALIVE_V6_BYTES  144u
#define LMAC_ALIVE      48u

int iwx_alive_read(const uint8_t *p, uint32_t length, struct iwx_alive *out)
{
    unsigned i;

    memset(out, 0, sizeof(*out));

    if (length == ALIVE_V4_BYTES) {
        out->version = 4;
    } else if (length == ALIVE_V5_BYTES) {
        out->version = 5;
    } else if (length == ALIVE_V6_BYTES) {
        out->version = 6;
    } else {
        return IWX_ERR_MALFORMED;
    }

    out->status     = get_le16(p);
    out->lmac_major = get_le32(p + 4);
    out->lmac_minor = get_le32(p + 8);
    for (i = 0; i < 2u; i++) {
        out->lmac_error[i] = get_le32(p + 4 + i * LMAC_ALIVE + 16);
    }
    out->log_event  = get_le32(p + 4 + 16 + 4);
    out->umac_major = get_le32(p + 100);
    out->umac_minor = get_le32(p + 104);
    out->umac_error = get_le32(p + 108);

    if (out->version >= 5u) {
        for (i = 0; i < 3u; i++) {
            out->sku[i] = get_le32(p + 116 + i * 4u);
        }
    }
    return IWX_OK;
}
