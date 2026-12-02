/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_NET_IWX_DECODE_H
#define KOSMOS_DRIVERS_NET_IWX_DECODE_H

/*
 * **Intel's Wi-Fi 6 radios in bytes** (`docs/wifi.md` W8): which chip a PCI
 * identifier and its revision register name, the firmware file it takes,
 * and that file read - for the driver that brings the ThinkPad T14's
 * AX201 up.
 *
 * Its own file, with no hardware and no system calls in it, for the reason
 * `rtl8xxxu_decode.c` has one: a firmware file is 1.4 MB off a disk, and
 * a section put in the wrong place is a chip that never says it is alive,
 * which looks exactly like a register written wrongly. QEMU has no model of
 * these chips, so `tools/test_iwx.c` holds all of this on the Mac first,
 * against the real file.
 *
 * **Where every number comes from.** OpenBSD's `iwx(4)` - `sys/dev/pci/
 * if_iwx.c`, `if_iwxreg.h` and `if_iwxvar.h` at master on 2 December 2026 -
 * cited by function or macro name; Linux's `iwlwifi` says the same things
 * at greater length. Intel publishes no datasheet; these drivers are the
 * description there is.
 *
 * **The first family only.** The 22000 family - AX200 and the AX201s - is
 * what `iwx` drives with the *context info* this driver will build, and
 * the T14's chip is one. The AX210 and after (`IWX_DEVICE_FAMILY_AX210`)
 * want a third generation of it, an IML and a PNVM, and are a row in the
 * table here and refused until somebody has one.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define IWX_OK              0
#define IWX_ERR_SHORT      -1   /* fewer bytes than the thing needs */
#define IWX_ERR_MAGIC      -2   /* not a TLV firmware file */
#define IWX_ERR_MALFORMED  -3   /* a length or a value that cannot be right */
#define IWX_ERR_TOO_MANY   -4   /* more sections than a chip can take */
#define IWX_ERR_UNKNOWN    -5   /* a TLV `iwx` does not know: refused, as it is */
#define IWX_ERR_SEPARATORS -6   /* the runtime image is not LMAC|UMAC|paging */

/*------------------------------------------------------------------ chips */

#define IWX_PCI_VENDOR_INTEL   0x8086u

enum iwx_family {
    IWX_FAMILY_NONE = 0,
    IWX_FAMILY_22000,       /* AX200, AX201: context info, as this driver */
    IWX_FAMILY_AX210,       /* AX210, AX211: gen3 context info, not yet */
};

/* `IWX_CSR_HW_REV` as `iwx_attach` keeps it: the type in 15:4 and the
 * step moved from 3:2 down to 1:0 shifted back up, its "old format". */
#define IWX_HW_REV_QU_B0       0x0334u
#define IWX_HW_REV_QU_C0       0x0338u
#define IWX_HW_REV_QUZ         0x0354u

/* What `iwx_attach`'s switch decides for a device. */
struct iwx_device {
    uint16_t        pci_device;
    const char     *model;          /* "AX201" */
    enum iwx_family family;
    const char     *firmware;       /* linux-firmware's path, "" if none */
    bool            integrated;     /* a CNVi radio inside the chipset */
    uint32_t        ltr_delay;      /* IWX_SOC_FLAGS_LTR_APPLY_DELAY_* */
    uint32_t        xtal_latency;   /* microseconds */
    bool            low_latency_xtal;
};

/* `IWX_SOC_FLAGS_LTR_APPLY_DELAY_*`, the values the SoC configuration
 * command carries in its flags. */
#define IWX_LTR_DELAY_NONE     0u
#define IWX_LTR_DELAY_200      1u
#define IWX_LTR_DELAY_2500     2u
#define IWX_LTR_DELAY_1820     3u

/* The hardware revision `iwx_attach` keeps, from the register's value. */
uint32_t iwx_hw_rev(uint32_t csr_hw_rev);

/*
 * The device `pci_device` is with that revision and RF id: false when it is
 * not a chip this driver knows, true with `out->family` NONE when it is one
 * that `iwx` itself refuses ("unsupported AX201 adapter").
 */
bool iwx_device_find(uint16_t pci_device, uint32_t hw_rev, uint32_t rf_id,
                     struct iwx_device *out);

/*---------------------------------------------------------- the firmware */

#define IWX_TLV_UCODE_MAGIC        0x0a4c5749u
#define IWX_UCODE_HEADER           88u      /* struct iwx_tlv_ucode_header */
#define IWX_SEPARATOR_CPU1_CPU2    0xFFFFCCCCu
#define IWX_SEPARATOR_PAGING       0xAAAABBBBu
#define IWX_SECTIONS_MAX           69u      /* IWX_UCODE_SECT_MAX */
#define IWX_CMD_VERSIONS_MAX       704u     /* IWX_MAX_FW_CMD_VERSIONS */
#define IWX_API_BITS               128u     /* IWX_NUM_UCODE_TLV_API */
#define IWX_CAPA_BITS              160u     /* IWX_NUM_UCODE_TLV_CAPA */
#define IWX_SCAN_CHANNELS_MAX      67u      /* IWX_MAX_SCAN_CHANNELS */
#define IWX_PROBE_MAX              512u     /* IWX_SCAN_OFFLOAD_PROBE_REQ_SIZE */

/* One section: where in the chip it goes, and its bytes in the file. */
struct iwx_section {
    uint32_t       offset;
    const uint8_t *data;
    uint32_t       length;
};

/* A command's version, as `IWX_UCODE_TLV_CMD_VERSIONS` lists them. */
struct iwx_cmd_version {
    uint8_t cmd;
    uint8_t group;
    uint8_t version;
    uint8_t notif_version;
};

struct iwx_firmware {
    char     name[65];              /* the header's human-readable string */
    uint32_t major, minor, api;     /* FW_VERSION, or the header's */
    uint32_t build;

    /* The runtime image (`SEC_RT`), in file order, separators included. */
    struct iwx_section sections[IWX_SECTIONS_MAX];
    unsigned count;
    /* ...and split as `iwx_init_fw_sec` splits it. */
    unsigned lmac, umac, paging;    /* how many of each */
    unsigned umac_at, paging_at;    /* the index of each part's first */
    uint32_t paging_bytes;          /* `IWX_UCODE_TLV_PAGING`'s size */

    uint32_t flags;                 /* IWX_UCODE_TLV_FLAGS */
    uint32_t phy_sku;               /* IWX_UCODE_TLV_PHY_SKU */
    uint32_t cpus;                  /* IWX_UCODE_TLV_NUM_OF_CPU */
    uint32_t scan_channels;         /* IWX_UCODE_TLV_N_SCAN_CHANNELS */
    uint32_t probe_max;             /* IWX_UCODE_TLV_PROBE_MAX_LEN */
    uint8_t  api_bits[IWX_API_BITS / 8];
    uint8_t  capa_bits[IWX_CAPA_BITS / 8];
    struct iwx_cmd_version cmd_versions[IWX_CMD_VERSIONS_MAX];
    unsigned cmd_count;
    uint32_t umac_error_table;      /* where the firmware says it failed */
    uint32_t lmac_error_table;
    const uint8_t *iml;             /* the AX210's; NULL for the 22000s */
    uint32_t iml_length;
};

/*
 * The file read as `iwx_read_firmware` reads it, and its runtime image
 * split. `out`'s sections point into `file`, which must outlive it.
 */
int iwx_firmware_read(const uint8_t *file, size_t length,
                      struct iwx_firmware *out);

bool iwx_firmware_api(const struct iwx_firmware *f, unsigned bit);
bool iwx_firmware_capa(const struct iwx_firmware *f, unsigned bit);

/* The version a command is spoken at, or 0 when the file does not say
 * (`iwx_lookup_cmd_ver`'s IWX_FW_CMD_VER_UNKNOWN is 99; 0 here). */
unsigned iwx_firmware_cmd_version(const struct iwx_firmware *f,
                                  uint8_t group, uint8_t cmd);

/* `IWX_UCODE_TLV_CAPA_*` and `_API_*` this driver asks about. */
#define IWX_CAPA_LAR_SUPPORT        1u
#define IWX_CAPA_UMAC_SCAN          2u
#define IWX_CAPA_DQA_SUPPORT        12u
#define IWX_CAPA_TLC_OFFLOAD        43u
#define IWX_API_WIDE_CMD_HDR        14u
#define IWX_API_ADAPTIVE_DWELL      32u
#define IWX_API_SCAN_EXT_CHAN_VER   58u

/*----------------------------------------------------------- context info */

/*
 * **The context info** (`iwx_ctxt_info_init`, `struct iwx_context_info`):
 * one page the driver fills and hands the chip's `CSR_CTXT_INFO_BA`, saying
 * where the receive ring's three parts are, where the command queue is, and
 * where every firmware section was copied. The chip then loads itself from
 * them (the 22000 family's "self load"), and says it is alive.
 *
 * 1,792 bytes, laid out by counting the struct by hand: version at 0,
 * control at 8, the RX queue's free, used and status addresses at 24, 32
 * and 40, the command queue at 48 with its size's exponent at 56, and the
 * firmware's addresses from 192 - 64 UMAC, 64 LMAC, 64 paging ("virtual").
 */
#define IWX_CONTEXT_INFO_BYTES     1792u
#define IWX_DRAM_ENTRIES           64u      /* IWX_MAX_DRAM_ENTRY */
#define IWX_RX_QUEUE_SIZE          512u     /* IWX_MQ_RX_TABLE_SIZE */
#define IWX_TX_QUEUE_SIZE          256u     /* IWX_TFD_QUEUE_SIZE_MAX */
#define IWX_RB_BYTES               4096u    /* IWX_CTXT_INFO_RB_SIZE_4K */

struct iwx_context_addrs {
    uint16_t mac_id;            /* IWX_CSR_HW_REV's low half, as read */
    uint64_t rx_free;           /* the free RBD ring */
    uint64_t rx_used;           /* the used RBD ring */
    uint64_t rx_status;         /* the status write pointer */
    uint64_t cmd_queue;         /* the command queue's TFDs */
    uint64_t lmac[IWX_DRAM_ENTRIES];
    uint64_t umac[IWX_DRAM_ENTRIES];
    uint64_t paging[IWX_DRAM_ENTRIES];
    unsigned lmac_count, umac_count, paging_count;
};

/* The context info in `out`; IWX_ERR_TOO_MANY past 64 of any part. */
int iwx_context_info(const struct iwx_context_addrs *a,
                     uint8_t out[IWX_CONTEXT_INFO_BYTES]);

/*------------------------------------------------------ what comes back */

/*
 * **A receive buffer's packets** (`iwx_rx_pkt`, `struct iwx_rx_packet`):
 * the chip writes one or more into each 4 KB buffer, each a word of length
 * and flags, a four-byte header, and its payload, the next one 64 bytes on
 * (`IWX_FH_RSCSR_FRAME_ALIGN`). A packet whose header is all zeros, or whose
 * first word is 0x55550000, marks the end.
 */
#define IWX_RX_FRAME_INVALID   0x55550000u
#define IWX_RX_FRAME_ALIGN     0x40u
#define IWX_RX_HEADER          8u       /* len_n_flags and the header */

struct iwx_rx_packet_view {
    uint8_t        code, group;         /* IWX_WIDE_ID's two halves */
    uint8_t        idx, qid;            /* the command it answers, if any */
    const uint8_t *payload;
    uint32_t       payload_length;
};

/*
 * The packet at `*offset` in a buffer of `room` bytes, and `*offset` moved
 * to the next one: false at the end of the buffer's packets, or for a
 * length that would run past the buffer.
 */
bool iwx_rx_packet(const uint8_t *buffer, size_t room, size_t *offset,
                   struct iwx_rx_packet_view *out);

/* The version the file gives a notification, or 0 (`iwx_lookup_notif_ver`). */
unsigned iwx_firmware_notif_version(const struct iwx_firmware *f,
                                    uint8_t group, uint8_t cmd);

/*
 * **The alive notification** (`IWX_ALIVE`, group 0 command 1): the chip
 * loaded its firmware and says so, with where its error logs are. Its
 * version is told apart by its size, as `iwx`'s own comment says it must be
 * before version 5: 116 bytes is v4, 128 v5, 144 v6 and v7.
 */
#define IWX_ALIVE_CMD          0x01u
#define IWX_ALIVE_STATUS_OK    0xCAFEu

struct iwx_alive {
    unsigned version;                   /* 4 to 7; 6 for v6 and v7 alike */
    uint16_t status;                    /* IWX_ALIVE_STATUS_OK */
    uint32_t lmac_major, lmac_minor;
    uint32_t umac_major, umac_minor;
    uint32_t lmac_error[2];             /* error_event_table_ptr, each CPU */
    uint32_t log_event;
    uint32_t umac_error;                /* error_info_addr */
    uint32_t sku[3];                    /* zero before v5 */
};

/* IWX_OK, or IWX_ERR_MALFORMED for a size no version has. */
int iwx_alive_read(const uint8_t *payload, uint32_t length,
                   struct iwx_alive *out);

/* The firmware's version as `iwx_fw_version_str` writes it: from major 35
 * the minor in hexadecimal, "77.3cda2a2c.0". */
void iwx_version_text(uint32_t major, uint32_t minor, uint32_t api,
                      char *out, size_t room);

#endif /* KOSMOS_DRIVERS_NET_IWX_DECODE_H */
