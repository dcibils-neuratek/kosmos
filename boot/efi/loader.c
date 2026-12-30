/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Kosmos's own UEFI loader: `\EFI\BOOT\BOOTX64.EFI` on the stick, where GRUB
 * used to be.
 *
 * **Why it exists.** On the ThinkPad T14 an image GRUB loaded arrived with
 * bytes already changed, before Kosmos ran an instruction - eleven pages of
 * the userland image on 11 September, and a machine dead before its first
 * screen on the 12th and the 13th - and only in some layouts: a disk a few
 * megabytes bigger, or a kernel a few kilobytes bigger, decided it. GRUB
 * reported nothing. And on its first run this loader found that under OVMF
 * the kernel's old place, 1 MB to 12 MB, holds ACPI NVS and the firmware's
 * boot-time data, which GRUB had been loading the kernel over. `thinkpad.md`
 * §6a has the whole account.
 *
 * **What this does instead, and why each step is here:**
 *
 *   - **The kernel's range is checked against the firmware's map** before
 *     anything large is allocated. Free pages in it are claimed by address,
 *     so nothing the firmware does later can be given them. Pages the
 *     firmware is only borrowing until ExitBootServices are left to it and
 *     filled after. Anything else - memory the firmware keeps, or memory
 *     already holding a loaded image - is refused on the screen, with the
 *     firmware's own entries, instead of being loaded over.
 *   - **The kernel is read into two copies, with a checksum per page**, and
 *     every buffer this loader allocates is checked to lie outside the
 *     kernel's range.
 *   - **Both copies are checked, and repaired from each other, before
 *     ExitBootServices and again after it.** Then the kernel is copied into
 *     place and every page of it is checked once more. What was repaired, and
 *     what could not be, reaches the kernel on its command line - so the
 *     fault that used to be silent is survived and reported.
 *   - The information structure carries the seven tags GRUB's did, built by
 *     `mbi.c`, so the kernel does not change; the jump is `trampoline.S`.
 *
 * **Every structure layout is the UEFI specification's**, checked against
 * gnu-efi's transcription of it (`efiapi.h`, `efiprot.h`, `eficon.h`,
 * `efidef.h`, `efierr.h`), with the offsets that matter asserted below.
 * Nothing is copied from gnu-efi.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "mbi.h"
#include "choice.h"
#include "sums.h"

#define EFIAPI __attribute__((ms_abi))

typedef uint64_t efi_status;
typedef uint16_t char16;
typedef void *efi_handle;

/* Status codes: an error has the top bit set (efibind.h, efierr.h). */
#define EFI_SUCCESS             0ull
#define EFI_ERROR               0x8000000000000000ull
#define EFI_LOAD_ERROR          (EFI_ERROR | 1u)
#define EFI_BUFFER_TOO_SMALL    (EFI_ERROR | 5u)
#define EFI_NOT_READY           (EFI_ERROR | 6u)

/* EFI_ALLOCATE_TYPE, and EFI_MEMORY_TYPE values (efidef.h). */
#define ALLOCATE_MAX_ADDRESS    1u
#define ALLOCATE_ADDRESS        2u
#define LOADER_CODE             1u
#define LOADER_DATA             2u
#define BOOT_SERVICES_CODE      3u
#define BOOT_SERVICES_DATA      4u
#define CONVENTIONAL            7u

#define FILE_MODE_READ          1ull
#define FILE_MODE_WRITE         2ull
#define PAGE                    4096u
#define BELOW_4G                0xFFFFFFFFull

/*------------------------------------------------------------------------
 * The firmware's tables, as far as this loader reads them.
 *----------------------------------------------------------------------*/

struct efi_guid {
    uint32_t a;
    uint16_t b;
    uint16_t c;
    uint8_t  d[8];
};

struct efi_table_header {
    uint64_t signature;
    uint32_t revision;
    uint32_t header_size;
    uint32_t crc32;
    uint32_t reserved;
};

struct efi_text_out {
    efi_status (EFIAPI *reset)(struct efi_text_out *self, uint8_t verify);
    efi_status (EFIAPI *output_string)(struct efi_text_out *self,
                                       const char16 *text);
    void *test_string;
    void *query_mode;
    void *set_mode;
    efi_status (EFIAPI *set_attribute)(struct efi_text_out *self,
                                       uint64_t attribute);
    efi_status (EFIAPI *clear_screen)(struct efi_text_out *self);
};

/* SIMPLE_TEXT_OUTPUT_INTERFACE's order (eficon.h). */
_Static_assert(offsetof(struct efi_text_out, set_attribute) == 40,
               "EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL.SetAttribute");
_Static_assert(offsetof(struct efi_text_out, clear_screen) == 48,
               "EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL.ClearScreen");

/* EFI_LIGHTGRAY on EFI_BACKGROUND_BLACK (eficon.h). */
#define TEXT_LIGHTGRAY_ON_BLACK 0x07u

struct efi_input_key {
    uint16_t scan_code;
    char16   unicode;
};

struct efi_text_in {
    efi_status (EFIAPI *reset)(struct efi_text_in *self, uint8_t verify);
    efi_status (EFIAPI *read_key)(struct efi_text_in *self,
                                  struct efi_input_key *key);
};

struct efi_configuration_table {
    struct efi_guid guid;
    void *table;
};

struct efi_boot_services;

struct efi_system_table {
    struct efi_table_header hdr;
    char16 *firmware_vendor;
    uint32_t firmware_revision;
    efi_handle con_in_handle;
    struct efi_text_in *con_in;
    efi_handle con_out_handle;
    struct efi_text_out *con_out;
    efi_handle std_err_handle;
    struct efi_text_out *std_err;
    void *runtime_services;
    struct efi_boot_services *boot;
    uint64_t table_entries;
    struct efi_configuration_table *tables;
};

/* The same two offsets `hal/pc/smbios.c` reads the table at. */
_Static_assert(offsetof(struct efi_system_table, table_entries) == 104,
               "EFI_SYSTEM_TABLE.NumberOfTableEntries");
_Static_assert(offsetof(struct efi_system_table, tables) == 112,
               "EFI_SYSTEM_TABLE.ConfigurationTable");

struct efi_boot_services {
    struct efi_table_header hdr;
    void *raise_tpl;
    void *restore_tpl;
    efi_status (EFIAPI *allocate_pages)(uint32_t how, uint32_t type,
                                        uint64_t pages, uint64_t *address);
    efi_status (EFIAPI *free_pages)(uint64_t address, uint64_t pages);
    efi_status (EFIAPI *get_memory_map)(uint64_t *map_bytes, uint8_t *map,
                                        uint64_t *key,
                                        uint64_t *descriptor_bytes,
                                        uint32_t *descriptor_version);
    efi_status (EFIAPI *allocate_pool)(uint32_t type, uint64_t bytes,
                                       void **buffer);
    efi_status (EFIAPI *free_pool)(void *buffer);
    void *create_event;
    void *set_timer;
    void *wait_for_event;
    void *signal_event;
    void *close_event;
    void *check_event;
    void *install_protocol_interface;
    void *reinstall_protocol_interface;
    void *uninstall_protocol_interface;
    efi_status (EFIAPI *handle_protocol)(efi_handle handle,
                                         const struct efi_guid *protocol,
                                         void **interface);
    void *reserved;
    void *register_protocol_notify;
    void *locate_handle;
    void *locate_device_path;
    void *install_configuration_table;
    void *load_image;
    void *start_image;
    void *exit;
    void *unload_image;
    efi_status (EFIAPI *exit_boot_services)(efi_handle image,
                                            uint64_t map_key);
    void *get_next_monotonic_count;
    efi_status (EFIAPI *stall)(uint64_t microseconds);
    efi_status (EFIAPI *set_watchdog_timer)(uint64_t timeout, uint64_t code,
                                            uint64_t data_bytes,
                                            char16 *data);
    void *connect_controller;
    void *disconnect_controller;
    void *open_protocol;
    void *close_protocol;
    void *open_protocol_information;
    void *protocols_per_handle;
    void *locate_handle_buffer;
    efi_status (EFIAPI *locate_protocol)(const struct efi_guid *protocol,
                                         void *registration,
                                         void **interface);
};

_Static_assert(offsetof(struct efi_boot_services, allocate_pages) == 40,
               "EFI_BOOT_SERVICES.AllocatePages");
_Static_assert(offsetof(struct efi_boot_services, handle_protocol) == 152,
               "EFI_BOOT_SERVICES.HandleProtocol");
_Static_assert(offsetof(struct efi_boot_services, exit_boot_services) == 232,
               "EFI_BOOT_SERVICES.ExitBootServices");
_Static_assert(offsetof(struct efi_boot_services, locate_protocol) == 320,
               "EFI_BOOT_SERVICES.LocateProtocol");

struct efi_loaded_image {
    uint32_t revision;
    efi_handle parent;
    struct efi_system_table *system;
    efi_handle device;          /* the volume this file was read from */
    void *file_path;
    void *reserved;
    uint32_t options_bytes;
    void *options;
    uint64_t image_base;        /* where the firmware put this loader */
    uint64_t image_bytes;
};

_Static_assert(offsetof(struct efi_loaded_image, device) == 24,
               "EFI_LOADED_IMAGE_PROTOCOL.DeviceHandle");
_Static_assert(offsetof(struct efi_loaded_image, image_base) == 64,
               "EFI_LOADED_IMAGE_PROTOCOL.ImageBase");

struct efi_file {
    uint64_t revision;
    efi_status (EFIAPI *open)(struct efi_file *self, struct efi_file **out,
                              const char16 *name, uint64_t mode,
                              uint64_t attributes);
    efi_status (EFIAPI *close)(struct efi_file *self);
    void *delete_file;
    efi_status (EFIAPI *read)(struct efi_file *self, uint64_t *bytes,
                              void *buffer);
    efi_status (EFIAPI *write)(struct efi_file *self, uint64_t *bytes,
                               const void *buffer);
    void *get_position;
    efi_status (EFIAPI *set_position)(struct efi_file *self, uint64_t at);
    efi_status (EFIAPI *get_info)(struct efi_file *self,
                                  const struct efi_guid *type,
                                  uint64_t *bytes, void *buffer);
    void *set_info;
    efi_status (EFIAPI *flush)(struct efi_file *self);
};

_Static_assert(offsetof(struct efi_file, get_info) == 64,
               "EFI_FILE_PROTOCOL.GetInfo");
_Static_assert(offsetof(struct efi_file, flush) == 80,
               "EFI_FILE_PROTOCOL.Flush");

struct efi_file_system {
    uint64_t revision;
    efi_status (EFIAPI *open_volume)(struct efi_file_system *self,
                                     struct efi_file **root);
};

/* EFI_FILE_INFO: Size, then FileSize, then the rest (efiprot.h). */
#define FILE_INFO_FILE_SIZE     8u

struct efi_gop_mode_info {
    uint32_t version;
    uint32_t width;
    uint32_t height;
    uint32_t pixel_format;
    uint32_t red_mask;
    uint32_t green_mask;
    uint32_t blue_mask;
    uint32_t reserved_mask;
    uint32_t pixels_per_scan_line;
};

struct efi_gop_mode {
    uint32_t max_mode;
    uint32_t mode;
    struct efi_gop_mode_info *info;
    uint64_t size_of_info;
    uint64_t frame_buffer_base;
    uint64_t frame_buffer_size;
};

struct efi_gop {
    efi_status (EFIAPI *query_mode)(struct efi_gop *self, uint32_t mode,
                                    uint64_t *size_of_info,
                                    struct efi_gop_mode_info **info);
    efi_status (EFIAPI *set_mode)(struct efi_gop *self, uint32_t mode);
    void *blt;
    struct efi_gop_mode *mode;
};

_Static_assert(offsetof(struct efi_gop_mode, frame_buffer_base) == 24,
               "EFI_GRAPHICS_OUTPUT_PROTOCOL_MODE.FrameBufferBase");
_Static_assert(offsetof(struct efi_gop_mode_info, pixels_per_scan_line) == 32,
               "EFI_GRAPHICS_OUTPUT_MODE_INFORMATION.PixelsPerScanLine");

/* EFI_GRAPHICS_PIXEL_FORMAT. `PIXEL_BLT_ONLY` has no framebuffer to write
 * to at all - the firmware will only copy blocks for you - so a mode in it
 * is a mode this cannot use. */
#define PIXEL_RGBX      0u
#define PIXEL_BGRX      1u
#define PIXEL_BITMASK   2u
#define PIXEL_BLT_ONLY  3u

static const struct efi_guid LOADED_IMAGE_GUID =
    { 0x5B1B31A1, 0x9562, 0x11d2, { 0x8E, 0x3F, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B } };
static const struct efi_guid FILE_SYSTEM_GUID =
    { 0x964e5b22, 0x6459, 0x11d2, { 0x8e, 0x39, 0x00, 0xa0, 0xc9, 0x69, 0x72, 0x3b } };
static const struct efi_guid FILE_INFO_GUID =
    { 0x09576e92, 0x6d3f, 0x11d2, { 0x8e, 0x39, 0x00, 0xa0, 0xc9, 0x69, 0x72, 0x3b } };
/* EFI_PXE_BASE_CODE_PROTOCOL_GUID, EDK2's `PxeBaseCode.h`. */
static const struct efi_guid PXE_GUID =
    { 0x03c4e603, 0xac28, 0x11d3, { 0x9a, 0x2d, 0x00, 0x90, 0x27, 0x3f, 0xc1, 0x4d } };
static const struct efi_guid GOP_GUID =
    { 0x9042a9de, 0x23dc, 0x4a38, { 0x96, 0xfb, 0x7a, 0xde, 0xd0, 0x80, 0x51, 0x6a } };
static const struct efi_guid ACPI_20_GUID =
    { 0x8868e871, 0xe4f1, 0x11d3, { 0xbc, 0x22, 0x00, 0x80, 0xc7, 0x3c, 0x88, 0x81 } };
static const struct efi_guid ACPI_10_GUID =
    { 0xeb9d2d30, 0x2d88, 0x11d3, { 0x9a, 0x16, 0x00, 0x90, 0x27, 0x3f, 0xc1, 0x4d } };

/*
 * **EFI_CONSOLE_CONTROL_PROTOCOL**, older than UEFI and not in its
 * specification, which some firmware still keeps its text console behind: in
 * graphics mode the console draws nothing at all. No header on this machine
 * has it. The GUID and both calls are read out of GRUB 2.12's own
 * `kernel.img`: its `grub_efi_set_text_mode` locates these sixteen bytes,
 * calls offset 0 with a mode to fill and two nulls, then offset 8 with the
 * mode wanted, and 0 is text. That is how GRUB's lines reached the
 * ThinkPad's screen when this loader's first ones did not.
 */
static const struct efi_guid CONSOLE_CONTROL_GUID =
    { 0xf42f7782, 0x012e, 0x4c12, { 0x99, 0x56, 0x49, 0xf9, 0x43, 0x04, 0xf7, 0x21 } };

#define CONSOLE_TEXT    0u

struct efi_console_control {
    efi_status (EFIAPI *get_mode)(struct efi_console_control *self,
                                  uint32_t *mode, uint8_t *graphics,
                                  uint8_t *input_locked);
    efi_status (EFIAPI *set_mode)(struct efi_console_control *self,
                                  uint32_t mode);
};

/* The trampoline's bytes, from `trampoline.S`. Hidden, so they are reached
 * PC-relative rather than through a GOT entry the image would have to fix up. */
extern const uint8_t efi_trampoline_start[] __attribute__((visibility("hidden")));
extern const uint8_t efi_trampoline_end[] __attribute__((visibility("hidden")));

/* The kernel's boot-log font, `tools/bdf2c.py` from Spleen 8x16: U+0020 to
 * U+007E, then one glyph for anything else, sixteen rows of eight bits each
 * with the leftmost pixel in the top bit. Hidden for the same reason. */
extern const unsigned char font_8x16[] __attribute__((visibility("hidden")));

/*------------------------------------------------------------------------
 * The three byte functions a compiler may call on its own, even here.
 *----------------------------------------------------------------------*/

void *memcpy(void *dst, const void *src, size_t n)
{
    uint8_t *d = dst;
    const uint8_t *s = src;

    while (n-- > 0) {
        *d++ = *s++;
    }

    return dst;
}

void *memset(void *dst, int value, size_t n)
{
    uint8_t *d = dst;

    while (n-- > 0) {
        *d++ = (uint8_t)value;
    }

    return dst;
}

int memcmp(const void *a, const void *b, size_t n)
{
    const uint8_t *x = a;
    const uint8_t *y = b;

    for (; n > 0; n--, x++, y++) {
        if (*x != *y) {
            return *x < *y ? -1 : 1;
        }
    }

    return 0;
}

static bool same_guid(const struct efi_guid *a, const struct efi_guid *b)
{
    return memcmp(a, b, sizeof(*a)) == 0;
}

static uint32_t get32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8)
           | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t get64(const uint8_t *p)
{
    return (uint64_t)get32(p) | ((uint64_t)get32(p + 4) << 32);
}

/* FNV-1a: a changed byte changes the answer, and it needs no tables. The
 * one in `sums.c`, which is the one the build's sums are taken with. */
static uint64_t fingerprint(const uint8_t *bytes, uint64_t size)
{
    return sums_fnv(bytes, size);
}

/*------------------------------------------------------------------------
 * Saying what it is doing, while there is a console to say it on.
 *----------------------------------------------------------------------*/

static struct efi_system_table *sys;
static struct efi_boot_services *boot;

/* False from the first ExitBootServices call: after it nothing may print. */
static bool console_up = true;

#define LINE_MAX 220u

struct line {
    char16   text[LINE_MAX + 3];
    unsigned n;
};

static void add_text(struct line *l, const char *s)
{
    while (*s != '\0' && l->n < LINE_MAX) {
        l->text[l->n++] = (char16)(uint8_t)*s++;
    }
}

static void add_text16(struct line *l, const char16 *s)
{
    while (s != NULL && *s != 0 && l->n < LINE_MAX) {
        l->text[l->n++] = *s++;
    }
}

static void add_hex(struct line *l, uint64_t v, unsigned digits)
{
    add_text(l, "0x");

    while (digits-- > 0 && l->n < LINE_MAX) {
        l->text[l->n++] = (char16)"0123456789abcdef"[(v >> (digits * 4)) & 0xF];
    }
}

static void add_dec(struct line *l, uint64_t v)
{
    char digits[21];
    int n = 0;

    do {
        digits[n++] = (char)('0' + v % 10);
        v /= 10;
    } while (v > 0);

    while (n > 0 && l->n < LINE_MAX) {
        l->text[l->n++] = (char16)digits[--n];
    }
}

static void begin(struct line *l)
{
    l->n = 0;
    add_text(l, "kosmos-boot: ");
}

static void draw_line(const struct line *l);

static void send(struct line *l)
{
    l->text[l->n] = '\r';
    l->text[l->n + 1] = '\n';
    l->text[l->n + 2] = 0;

    if (console_up && sys->con_out != NULL) {
        sys->con_out->output_string(sys->con_out, l->text);
    }

    /*
     * **And onto the screen by this loader's own hand.** Whether the
     * firmware's console shows is the firmware's business, and on the
     * ThinkPad it showed nothing: a refusal waited for a key behind a black
     * screen. The framebuffer is the path the kernel's boot log already
     * takes on that machine.
     */
    if (console_up) {
        draw_line(l);
    }
}

static void say(const char *text)
{
    struct line l;

    begin(&l);
    add_text(&l, text);
    send(&l);
}

/*
 * **A refusal waits for a key.** It is the last thing this machine will
 * show before the firmware takes it back, and a laptop has nothing else to
 * read it on.
 */
static bool over_network;

#define FETCH_SECONDS   180u    /* the whole load, over the network */
#define REFUSED_SECONDS 30u     /* a refusal's time on the screen, there */
#define BACK_SECONDS    8u      /* and a new Kosmos's, before the old one */

static bool new_one;            /* what is being loaded is an update, tried once */

/*
 * Has the firmware restart the machine unless this is called again within
 * `seconds`. 0 stops the count.
 */
static void restart_after(uint64_t seconds)
{
    boot->set_watchdog_timer(seconds, 0x10000, 0, NULL);
}

static efi_status refuse(const char *why, efi_status status)
{
    struct efi_input_key key;
    struct line l;

    begin(&l);
    add_text(&l, why);

    if (status != EFI_SUCCESS) {
        add_text(&l, " (status ");
        add_hex(&l, status, 16);
        add_text(&l, ")");
    }

    send(&l);

    if (new_one) {
        say("This is a new Kosmos and it cannot start. The machine restarts "
            "into the one from before.");
        restart_after(BACK_SECONDS);

        for (;;) {
            boot->stall(1000000);
        }
    }

    if (over_network) {
        restart_after(REFUSED_SECONDS);
        say("Kosmos cannot start from the network. This machine restarts in "
            "30 seconds to try again. Press a key to return to the firmware.");
    } else {
        say("Kosmos cannot start from this stick. Press a key to return to "
            "the firmware.");
    }

    if (sys->con_in != NULL) {
        sys->con_in->reset(sys->con_in, 0);

        while (sys->con_in->read_key(sys->con_in, &key) == EFI_NOT_READY) {
            boot->stall(50000);
        }
    }

    restart_after(0);

    return EFI_LOAD_ERROR;
}

/*------------------------------------------------------------------------
 * The kernel's range, against the firmware's map.
 *----------------------------------------------------------------------*/

/*
 * A map read into the loader's own memory, not a pool: this runs before the
 * kernel's range is claimed, and a pool allocated now could be a piece of it.
 */
static uint8_t claim_map[64u * 1024];

static const char *type_name(uint32_t type)
{
    switch (type) {
    case 0:  return "reserved";
    case 1:  return "a loaded image's code";
    case 2:  return "a loaded image's data";
    case 3:  return "boot services code";
    case 4:  return "boot services data";
    case 5:  return "runtime services code";
    case 6:  return "runtime services data";
    case 7:  return "free";
    case 8:  return "unusable";
    case 9:  return "ACPI tables";
    case 10: return "ACPI NVS";
    case 11: return "a device window";
    default: return "another kind";
    }
}

/*
 * **Claim what is free, leave what is borrowed, refuse what is kept.**
 *
 * Free pages are allocated by address, so nothing the firmware allocates
 * later lands in them. Boot services memory is the firmware's until
 * ExitBootServices and nobody's after, so the kernel is copied over it then.
 * Everything else - ACPI NVS, runtime services, reserved memory, device
 * windows, and a loaded image's pages, which may be this loader's own - is
 * refused, with each entry printed, because loading over it is what the
 * old loader did.
 */
static bool claim_range(uint64_t lo, uint64_t hi, uint64_t *borrowed,
                        efi_status *status)
{
    uint64_t bytes = sizeof(claim_map), key, descriptor = 0, at;
    uint32_t version;
    bool ok = true;

    *borrowed = 0;
    *status = boot->get_memory_map(&bytes, claim_map, &key, &descriptor,
                                   &version);

    if (*status != EFI_SUCCESS || descriptor < EFI_DESCRIPTOR_MIN) {
        say("the firmware will not describe its memory");
        return false;
    }

    for (at = 0; at + descriptor <= bytes; at += descriptor) {
        uint32_t type = get32(claim_map + at);
        uint64_t base = get64(claim_map + at + 8);
        uint64_t end = base + get64(claim_map + at + 24) * PAGE;

        if (end <= lo || base >= hi || type == CONVENTIONAL
            || type == BOOT_SERVICES_CODE || type == BOOT_SERVICES_DATA) {
            continue;
        }

        if (ok) {
            struct line l;

            begin(&l);
            add_text(&l, "the kernel must be at ");
            add_hex(&l, lo, 8);
            add_text(&l, "..");
            add_hex(&l, hi, 8);
            add_text(&l, ", and the firmware keeps part of it:");
            send(&l);
            ok = false;
        }

        {
            struct line l;

            begin(&l);
            add_text(&l, "  ");
            add_hex(&l, base, 8);
            add_text(&l, "..");
            add_hex(&l, end, 8);
            add_text(&l, "  ");
            add_text(&l, type_name(type));
            send(&l);
        }
    }

    if (!ok) {
        return false;
    }

    for (at = 0; at + descriptor <= bytes; at += descriptor) {
        uint32_t type = get32(claim_map + at);
        uint64_t base = get64(claim_map + at + 8);
        uint64_t end = base + get64(claim_map + at + 24) * PAGE;
        uint64_t from, to;

        if (end <= lo || base >= hi) {
            continue;
        }

        from = base > lo ? base : lo;
        to = end < hi ? end : hi;

        if (type != CONVENTIONAL) {
            *borrowed += to - from;
            continue;
        }

        *status = boot->allocate_pages(ALLOCATE_ADDRESS, LOADER_CODE,
                                       (to - from) / PAGE, &from);

        if (*status != EFI_SUCCESS) {
            say("the firmware would not let the kernel's free pages be "
                "claimed");
            return false;
        }
    }

    return true;
}

/*------------------------------------------------------------------------
 * Files.
 *----------------------------------------------------------------------*/

static efi_status open_file(struct efi_file *root, const char16 *name,
                            struct efi_file **file, uint64_t *size)
{
    uint8_t info[512];
    uint64_t bytes = sizeof(info);
    efi_status status;

    status = root->open(root, file, name, FILE_MODE_READ, 0);

    if (status != EFI_SUCCESS) {
        return status;
    }

    status = (*file)->get_info(*file, &FILE_INFO_GUID, &bytes, info);

    if (status != EFI_SUCCESS) {
        (*file)->close(*file);
        return status;
    }

    *size = get64(info + FILE_INFO_FILE_SIZE);
    return EFI_SUCCESS;
}

/* In pieces, because some firmware reads a large file badly in one call. */
static efi_status read_all(struct efi_file *file, uint8_t *into, uint64_t size)
{
    uint64_t done = 0;

    while (done < size) {
        uint64_t n = size - done;
        efi_status status;

        if (n > 16u * 1024 * 1024) {
            n = 16u * 1024 * 1024;
        }

        status = file->read(file, &n, into + done);

        if (status != EFI_SUCCESS) {
            return status;
        }

        if (n == 0) {
            return EFI_LOAD_ERROR;      /* the file ended before its size */
        }

        done += n;
    }

    return EFI_SUCCESS;
}

/*------------------------------------------------------------------------
 * **The network, when the firmware booted this loader from it**
 * (`roadmap.md`, the M700 booted over the network).
 *
 * The firmware's own PXE Base Code protocol, which it used to fetch this
 * file: the same TFTP server holds the kernel, its sums and its command
 * line beside it. Laid out from EDK2's `MdePkg/Include/Protocol/
 * PxeBaseCode.h` and `Uefi/UefiBaseType.h` (edk2-stable202408), and every
 * offset this reads is held to that header below, so a misreading is a
 * build that will not compile rather than a boot that reads the wrong
 * bytes. Only what is used is named.
 *----------------------------------------------------------------------*/

/* EFI_IP_ADDRESS: sixteen bytes, IPv4 in the first four. */
struct efi_ip {
    uint32_t addr[4];
};

#define PXE_PACKET_BYTES        1472u   /* EFI_PXE_BASE_CODE_PACKET */
#define DHCPV4_SIADDR           20u     /* BootpSiAddr within a DHCPv4 packet */

struct efi_pxe_mode {
    uint8_t started, ipv6_available, ipv6_supported, using_ipv6;
    uint8_t bis_supported, bis_detected, auto_arp, send_guid;
    uint8_t dhcp_discover_valid, dhcp_ack_received, proxy_offer_received;
    uint8_t pxe_discover_valid, pxe_reply_received, pxe_bis_reply_received;
    uint8_t icmp_error_received, tftp_error_received, make_callbacks;
    uint8_t ttl, tos;
    struct efi_ip station_ip, subnet_mask;
    uint8_t dhcp_discover[PXE_PACKET_BYTES];
    uint8_t dhcp_ack[PXE_PACKET_BYTES];
    uint8_t proxy_offer[PXE_PACKET_BYTES];
    uint8_t pxe_discover[PXE_PACKET_BYTES];
    uint8_t pxe_reply[PXE_PACKET_BYTES];
    /* PxeBisReply, the filter, the caches and the errors follow, unread. */
};

/* EFI_PXE_BASE_CODE_TFTP_OPCODE. */
#define TFTP_GET_FILE_SIZE      1u
#define TFTP_READ_FILE          2u

struct efi_pxe {
    uint64_t revision;
    void *start, *stop, *dhcp, *discover;
    efi_status (EFIAPI *mtftp)(struct efi_pxe *self, uint32_t operation,
                               void *buffer, uint8_t overwrite,
                               uint64_t *buffer_size, uint64_t *block_size,
                               struct efi_ip *server, const uint8_t *filename,
                               void *info, uint8_t dont_use_buffer);
    void *udp_write, *udp_read, *set_ip_filter, *arp, *set_parameters;
    void *set_station_ip, *set_packets;
    struct efi_pxe_mode *mode;
};

_Static_assert(__builtin_offsetof(struct efi_pxe_mode, station_ip) == 20,
               "EFI_PXE_BASE_CODE_MODE.StationIp follows 19 bytes, aligned to 4");
_Static_assert(__builtin_offsetof(struct efi_pxe_mode, dhcp_discover) == 52,
               "EFI_PXE_BASE_CODE_MODE.DhcpDiscover");
_Static_assert(__builtin_offsetof(struct efi_pxe_mode, dhcp_ack) == 1524,
               "EFI_PXE_BASE_CODE_MODE.DhcpAck");
_Static_assert(__builtin_offsetof(struct efi_pxe_mode, proxy_offer) == 2996,
               "EFI_PXE_BASE_CODE_MODE.ProxyOffer");
_Static_assert(__builtin_offsetof(struct efi_pxe_mode, pxe_reply) == 5940,
               "EFI_PXE_BASE_CODE_MODE.PxeReply");
_Static_assert(__builtin_offsetof(struct efi_pxe, mtftp) == 40,
               "EFI_PXE_BASE_CODE_PROTOCOL.Mtftp, fifth after Revision");
_Static_assert(__builtin_offsetof(struct efi_pxe, mode) == 104,
               "EFI_PXE_BASE_CODE_PROTOCOL.Mode, after twelve calls");

/*
 * **Where this loader's files are**: the stick's filesystem, or the TFTP
 * server the firmware fetched this loader from. One of the two is set.
 */
struct source {
    struct efi_file *root;
    struct efi_pxe *pxe;
    struct efi_ip server;
    bool places;                /* a stick whose files have room to spare */
};

/* A TFTP block that fits an Ethernet frame whole: 1500 less the IP, UDP
 * and TFTP headers. The server may say less, and the firmware takes that. */
#define TFTP_BLOCK      1468u

/*
 * A file's size, from wherever the files are - over the network, TFTP's
 * `tsize` option, which dnsmasq and QEMU's own server both answer.
 */
static efi_status source_size(const struct source *src, const char16 *stick,
                              const char *net, uint64_t *size)
{
    struct efi_file *file;
    efi_status status;

    if (src->root != NULL) {
        status = open_file(src->root, stick, &file, size);

        if (status == EFI_SUCCESS) {
            file->close(file);
        }

        return status;
    }

    {
        struct efi_ip server = src->server;
        uint64_t block = TFTP_BLOCK;

        *size = 0;
        return src->pxe->mtftp(src->pxe, TFTP_GET_FILE_SIZE, NULL, 0, size,
                               &block, &server, (const uint8_t *)net, NULL, 0);
    }
}

/*
 * A whole file into `into`, at most `max` bytes, and how many it was. From
 * the stick in pieces, as `read_all` reads; over the network in one TFTP
 * transfer, which the firmware fills and says the length of.
 */
static efi_status source_read(const struct source *src, const char16 *stick,
                              const char *net, uint8_t *into, uint64_t max,
                              uint64_t *size)
{
    struct efi_file *file;
    efi_status status;

    if (src->root != NULL) {
        status = open_file(src->root, stick, &file, size);

        if (status != EFI_SUCCESS) {
            return status;
        }

        if (*size > max) {
            *size = max;
        }

        status = read_all(file, into, *size);
        file->close(file);
        return status;
    }

    {
        struct efi_ip server = src->server;
        uint64_t block = TFTP_BLOCK;

        *size = max;
        return src->pxe->mtftp(src->pxe, TFTP_READ_FILE, into, 0, size, &block,
                               &server, (const uint8_t *)net, NULL, 0);
    }
}

/* Where to say a file came from. */
static const char *from_where(const struct source *src)
{
    return src->root != NULL ? "the stick" : "the network";
}

static void add_ip(struct line *l, const struct efi_ip *ip)
{
    const uint8_t *b = (const uint8_t *)ip->addr;
    unsigned i;

    for (i = 0; i < 4; i++) {
        if (i > 0) {
            add_text(l, ".");
        }

        add_dec(l, b[i]);
    }
}

/*
 * **The boot server**, out of what the firmware received: a PXE server's
 * reply if there was one, a proxy's offer - dnsmasq's, beside the router -
 * if not, and the DHCP answer itself otherwise, as QEMU's own server gives.
 * Its next-server field, `siaddr`, is the TFTP server.
 */
static bool boot_server(const struct efi_pxe_mode *mode, struct efi_ip *out)
{
    const uint8_t *packet = mode->pxe_reply_received ? mode->pxe_reply
                          : mode->proxy_offer_received ? mode->proxy_offer
                          : mode->dhcp_ack_received ? mode->dhcp_ack : NULL;
    uint8_t *to = (uint8_t *)out->addr;

    memset(out, 0, sizeof(*out));

    if (packet == NULL) {
        return false;
    }

    memcpy(to, packet + DHCPV4_SIADDR, 4);
    return to[0] != 0 || to[1] != 0 || to[2] != 0 || to[3] != 0;
}

/*
 * **Whether what was read is what the build wrote**, against the sums
 * `mkusb_image.py` put beside the file.
 *
 * Everything else this loader checks is about memory: its fingerprints are
 * taken from what was read, so a stick that handed over bytes the build
 * never wrote passed all of it. A difference is a refusal - said with how
 * many pages and the first, while there is a screen to say it on. A stick
 * with no sums beside the file, made before they existed, is said to be
 * unchecked and used, and `checked` is left false for the kernel's line.
 *
 * Answers NULL when the file may be used, and the refusal otherwise.
 */
static const char *against_build(const struct source *src, const char16 *name,
                                 const char *net_name, const char *what,
                                 const uint8_t *data, uint64_t size,
                                 bool *checked)
{
    struct sums_result r;
    struct line l;
    uint64_t sums_size = 0, got = 0;
    void *pool = NULL;

    *checked = false;

    if (source_size(src, name, net_name, &sums_size) != EFI_SUCCESS) {
        begin(&l);
        add_text(&l, what);
        add_text(&l, ": no sums beside it on ");
        add_text(&l, from_where(src));
        add_text(&l, ", so what was read is not checked against the build");
        send(&l);
        return NULL;
    }

    if (src->places && sums_size > SUMS_HEADER) {
        uint64_t need = SUMS_HEADER + (size + SUMS_PAGE - 1) / SUMS_PAGE * 8u;

        sums_size = need < sums_size ? need : sums_size;
    }

    if (sums_size > 64u * 1024 * 1024
        || boot->allocate_pool(LOADER_DATA, sums_size + 1, &pool) != EFI_SUCCESS
        || source_read(src, name, net_name, pool, sums_size, &got) != EFI_SUCCESS
        || got != sums_size) {
        return "the build's sums could not be read";
    }

    sums_check(data, size, pool, sums_size, &r);
    begin(&l);
    add_text(&l, what);

    switch (r.verdict) {
    case SUMS_SAME:
        add_text(&l, " is the build's, page for page: ");
        add_dec(&l, r.pages);
        add_text(&l, " pages");
        send(&l);
        *checked = true;
        return NULL;

    case SUMS_DIFFER:
        add_text(&l, ": ");
        add_dec(&l, r.wrong);
        add_text(&l, " of its ");
        add_dec(&l, r.pages);
        add_text(&l, r.wrong == 1 ? " pages is not the build's, the first page "
                                  : " pages are not the build's, the first page ");
        add_dec(&l, r.first);
        add_text(&l, ", at byte ");
        add_hex(&l, r.first * SUMS_PAGE, 8);
        send(&l);
        return "this stick does not hold the files the build wrote";

    case SUMS_SIZE:
        add_text(&l, " is ");
        add_dec(&l, size);
        add_text(&l, " bytes on ");
        add_text(&l, from_where(src));
        add_text(&l, ", and the build wrote ");
        add_dec(&l, r.built);
        send(&l);
        return "this stick does not hold the files the build wrote";

    default:
        add_text(&l, ": the sums beside it are not a sums file");
        send(&l);
        return "the build's sums on this stick are damaged";
    }
}

/*------------------------------------------------------------------------
 * Which Kosmos on the stick to start (`choice.h`, `docs/selfupdate.md`).
 *----------------------------------------------------------------------*/

struct place {
    const char16 *kernel, *sums;
    unsigned number;            /* 1 or 2; 0 on a stick with one place */
    uint64_t size;              /* the Kosmos's own bytes; 0: the file's */
    bool back;                  /* a new one was tried, and did not get there */
    bool careful;               /* the last start did not finish */
};

/* Writes `c` over the older record. False when the stick would not take it. */
static bool keep_choice(struct efi_file *root, struct choice *c)
{
    uint8_t sector[CHOICE_SECTOR];
    struct efi_file *file;
    uint64_t n = sizeof(sector);
    unsigned at = choice_write(c, sector);
    bool ok;

    if (root->open(root, &file, u"\\boot\\choice",
                   FILE_MODE_READ | FILE_MODE_WRITE, 0) != EFI_SUCCESS) {
        return false;
    }

    ok = file->set_position(file, at * CHOICE_SECTOR) == EFI_SUCCESS
         && file->write(file, &n, sector) == EFI_SUCCESS
         && n == sizeof(sector)
         && file->flush(file) == EFI_SUCCESS;

    return file->close(file) == EFI_SUCCESS && ok;
}

/* The size the build's sums give the Kosmos in the first place. */
static uint64_t summed_size(const struct source *src)
{
    uint8_t head[SUMS_HEADER];
    uint64_t got = 0;

    if (source_read(src, u"\\boot\\kosmos.sums", NULL, head, sizeof(head),
                    &got) != EFI_SUCCESS
        || got != sizeof(head) || get64(head) != SUMS_MAGIC) {
        return 0;
    }

    return get64(head + 8);
}

/*
 * The place to load from. A new Kosmos is written down as tried before it is
 * loaded, so one that hangs is started once; if that cannot be written, the
 * one that works is started instead.
 */
static void choose_place(struct source *src, struct place *p)
{
    uint8_t file[CHOICE_BYTES];
    struct choice c;
    struct line l;
    uint64_t got = 0;
    bool changed = false, noted, careful;

    p->careful = false;
    p->kernel = u"\\boot\\kosmos.bin";
    p->sums = u"\\boot\\kosmos.sums";
    p->number = 0;
    p->size = 0;
    p->back = false;

    if (src->root == NULL
        || source_read(src, u"\\boot\\choice", NULL, file, sizeof(file),
                       &got) != EFI_SUCCESS) {
        return;
    }

    src->places = true;

    if (!choice_read(file, got, &c)) {
        say("which Kosmos to start cannot be read on this stick; the first "
            "one is");
        p->number = 1;
        p->size = summed_size(src);
        return;
    }

    p->number = choice_start(&c, &changed);
    noted = choice_begin(&c, p->number, &careful);

    /* Careful only where a start can be written down: a stick that takes no
     * notes would be careful for ever. */
    if (!changed && !noted) {
        careful = false;
    } else if (!keep_choice(src->root, &c)) {
        careful = false;

        if (changed) {
            say("the stick will not take a note that the new Kosmos was tried, "
                "so the one from before starts");
            p->number = c.good;
            changed = false;
        }
    }

    p->careful = careful;

    new_one = changed;
    p->back = c.trying != 0 && p->number == c.good;
    p->size = c.size[p->number - 1];

    if (p->number == 2) {
        p->kernel = u"\\boot\\second.bin";
        p->sums = u"\\boot\\second.sums";
    }

    begin(&l);
    add_text(&l, "the Kosmos in place ");
    add_dec(&l, p->number);
    add_text(&l, new_one ? ", new, for the first time"
                 : p->back ? ": the new one was started and did not get there"
                 : ", the one that worked last");
    send(&l);

    if (careful) {
        say("the last start did not finish: the drivers the desktop can do "
            "without are left out of this one");
    }
}

/*------------------------------------------------------------------------
 * The kernel: two copies, a checksum a page, and the place it goes.
 *----------------------------------------------------------------------*/

struct kernel {
    struct mb2_image img;
    uint64_t lo, hi;            /* its range, in whole pages */
    const uint8_t *a;           /* the file's bytes to load, twice */
    uint8_t *copy_a, *copy_b;
    uint64_t *prints;           /* one fingerprint per page of them */
    uint64_t pages;
};

static bool outside(const struct kernel *k, uint64_t at, uint64_t bytes)
{
    return at + bytes <= k->lo || at >= k->hi;
}

static uint64_t page_bytes(const struct kernel *k, uint64_t page)
{
    uint64_t left = k->img.load_bytes - page * PAGE;

    return left < PAGE ? left : PAGE;
}

/*
 * Both copies against the checksums taken when the file was read, each
 * page repaired from the other where only one is wrong. Answers the pages
 * repaired; `lost` counts those wrong in both.
 */
static uint64_t mend_copies(struct kernel *k, uint64_t *lost)
{
    uint64_t page, mended = 0;

    for (page = 0; page < k->pages; page++) {
        uint8_t *a = k->copy_a + page * PAGE;
        uint8_t *b = k->copy_b + page * PAGE;
        uint64_t n = page_bytes(k, page);
        bool good_a = fingerprint(a, n) == k->prints[page];
        bool good_b = fingerprint(b, n) == k->prints[page];

        if (good_a && !good_b) {
            memcpy(b, a, n);
            mended++;
        } else if (!good_a && good_b) {
            memcpy(a, b, n);
            mended++;
        } else if (!good_a && !good_b) {
            (*lost)++;
        }
    }

    return mended;
}

/*
 * The kernel in its place, checked page by page and repaired from a copy.
 * Answers the pages repaired; `lost` counts those that stayed wrong.
 */
static uint64_t mend_placed(struct kernel *k, uint64_t *lost)
{
    uint64_t page, mended = 0;

    for (page = 0; page < k->pages; page++) {
        uint8_t *placed = (uint8_t *)(uintptr_t)(k->img.load_addr + page * PAGE);
        uint64_t n = page_bytes(k, page);

        if (fingerprint(placed, n) == k->prints[page]) {
            continue;
        }

        memcpy(placed, k->copy_a + page * PAGE, n);
        mended++;

        if (fingerprint(placed, n) != k->prints[page]) {
            (*lost)++;
        }
    }

    return mended;
}

/* Five digits into a fixed field, so it can be written after the structure
 * holding it is finished. */
static void digits5(char *at, uint64_t v)
{
    int i;

    if (v > 99999) {
        v = 99999;
    }

    for (i = 4; i >= 0; i--) {
        at[i] = (char)('0' + v % 10);
        v /= 10;
    }
}

/*------------------------------------------------------------------------
 * The command line.
 *----------------------------------------------------------------------*/

/*
 * **The words a stick or the network gives, and room for the loader's own
 * after them** (`kosmos-boot/...`, about 140 characters). The words were
 * read into 200 bytes while the line was 384: from a stick a longer file
 * was cut silently, and over the network its read failed and the kernel was
 * told nothing - on 11 October the M700 came up with no `/Home`, no desktop
 * and no Telnet, from a line of 278. `tools/mkusb_image.py` and
 * `tools/netboot.py` refuse words over `CMDLINE_WORDS` when they write
 * them; this refuses them when it reads them.
 */
#define CMDLINE_WORDS 384u
#define CMDLINE_MAX   640u

/*
 * `\boot\kosmos.cmdline`, from the stick or the boot server: the same line
 * for every machine. Only the characters `mkusb_image.py` allows through;
 * anything else ends the line. False when it is too long to read whole.
 */
static bool read_cmdline(const struct source *src, char *out, unsigned max,
                         unsigned *got)
{
    uint64_t size = 0;
    uint8_t text[CMDLINE_WORDS + 2];        /* the words, a newline, and one more */
    unsigned n = 0, i;
    efi_status status = source_read(src, u"\\boot\\kosmos.cmdline", "boot/kosmos.cmdline",
                                    text, sizeof(text), &size);

    /* Too long: a stick's read is cut at the buffer, and the network's
     * fails saying how big the file is. Either way, not a line to boot by. */
    *got = 0;

    if (size > CMDLINE_WORDS + 1u) {
        return false;
    }

    if (status == EFI_SUCCESS) {
        for (i = 0; i < size && n + 1 < max; i++) {
            char c = (char)text[i];

            if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
                  || (c >= '0' && c <= '9') || c == '_' || c == '.'
                  || c == '/' || c == '=' || c == ',' || c == ':'
                  || c == '-' || c == ' ')) {
                break;
            }

            out[n++] = c;
        }
    }

    while (n > 0 && out[n - 1] == ' ') {
        n--;
    }

    *got = n;
    return true;
}

static void append(char *line, unsigned *n, const char *text)
{
    while (*text != '\0' && *n + 1 < CMDLINE_MAX) {
        line[(*n)++] = *text++;
    }

    line[*n] = '\0';
}

/*------------------------------------------------------------------------
 * The screen.
 *----------------------------------------------------------------------*/

static void mask_shape(uint32_t mask, uint8_t *at, uint8_t *bits)
{
    uint8_t a = 0, b = 0;

    while (mask != 0 && (mask & 1u) == 0) {
        mask >>= 1;
        a++;
    }

    while ((mask & 1u) != 0) {
        mask >>= 1;
        b++;
    }

    *at = a;
    *bits = b;
}

struct screen {
    bool     valid;
    uint64_t addr;
    uint32_t pitch, width, height;
    uint8_t  red_at, red_bits, green_at, green_bits, blue_at, blue_bits;
};

/*
 * **The largest mode the firmware offers, chosen** - `roadmap.md` 5zd-a.
 *
 * Diego's ThinkCentre M700 came up at 800x600 on a monitor that does
 * 3440x1440, and had driven 3440x1440 under Linux on the same machine: the
 * mode was in the firmware's list all along and nobody asked for it. What
 * this used to do was read `gop->mode` - whatever mode the firmware happened
 * to be in - which is the mode the firmware picked for its own setup screen.
 *
 * **Every mode is asked about and the largest taken**, by pixel count, with
 * the wider one first where two hold the same number. A mode whose format is
 * `PIXEL_BLT_ONLY` has no framebuffer to write into and is passed over; so
 * is one this cannot work out a pixel's shape for, since `probe_screen`
 * below would refuse it and the screen would be lost rather than small.
 *
 * **`chosen` is what it is worth saying afterwards**: which mode, how many
 * there were, and whether it had to be changed at all. The firmware's own
 * mode is often already the largest on a machine with one output.
 *
 * Nothing here fails: a firmware that will not answer `QueryMode`, or will
 * not take `SetMode`, leaves the mode as it was, which is what every machine
 * before this got.
 */
struct chosen_mode {
    uint32_t mode;          /* the one in force when this is done */
    uint32_t modes;         /* how many the firmware has */
    uint32_t width, height; /* of the one chosen */
    bool     changed;
};

static void choose_mode(struct efi_gop *gop, struct chosen_mode *out)
{
    uint64_t pixels = 0;
    uint32_t best = gop->mode->mode, i;

    out->mode = gop->mode->mode;
    out->modes = gop->mode->max_mode;
    out->width = gop->mode->info->width;
    out->height = gop->mode->info->height;
    out->changed = false;

    for (i = 0; i < gop->mode->max_mode; i++) {
        struct efi_gop_mode_info *info = NULL;
        uint64_t size = 0, area;

        if (gop->query_mode(gop, i, &size, &info) != EFI_SUCCESS
            || info == NULL || size < sizeof(*info)) {
            continue;
        }

        area = (uint64_t)info->width * info->height;

        if (info->pixel_format != PIXEL_BLT_ONLY && info->width != 0
            && info->height != 0
            && (area > pixels
                || (area == pixels && info->width > out->width))) {
            pixels = area;
            best = i;
            out->width = info->width;
            out->height = info->height;
        }

        boot->free_pool(info);
    }

    if (best != gop->mode->mode && gop->set_mode(gop, best) == EFI_SUCCESS) {
        out->changed = true;
    }

    /* What the firmware says it is in, which after a refused `SetMode` is
     * the mode it was in before - so this is read rather than assumed. */
    out->mode = gop->mode->mode;
    out->width = gop->mode->info->width;
    out->height = gop->mode->info->height;
}

/*
 * **A mode named on the command line**, `video=1920x1080` in
 * `\boot\kosmos.cmdline`, which is a file on the stick's FAT partition and
 * so is a file somebody can edit on another computer.
 *
 * That is the point of it: the largest mode is the right default and it is
 * a default that can go wrong - a firmware that offers a mode the monitor
 * will not show leaves a black screen, and a machine with no keyboard
 * cannot be told anything except through this file. So the escape hatch is
 * a text editor and a USB port.
 *
 * An exact match only. A near miss would be a mode nobody asked for, and
 * the loader says what it did either way.
 */
static bool wanted_mode(const char *cmdline, uint32_t *w, uint32_t *h)
{
    const char *at = cmdline;

    while (*at != '\0') {
        if ((at == cmdline || at[-1] == ' ')
            && at[0] == 'v' && at[1] == 'i' && at[2] == 'd' && at[3] == 'e'
            && at[4] == 'o' && at[5] == '=') {
            uint32_t got = 0;

            at += 6;
            *w = 0;
            *h = 0;

            while (*at >= '0' && *at <= '9') {
                *w = *w * 10u + (uint32_t)(*at++ - '0');
                got++;
            }

            if (got == 0 || *at != 'x') {
                return false;
            }

            at++;
            got = 0;

            while (*at >= '0' && *at <= '9') {
                *h = *h * 10u + (uint32_t)(*at++ - '0');
                got++;
            }

            return got > 0 && *w > 0 && *h > 0;
        }

        at++;
    }

    return false;
}

/*
 * The screen, in the largest mode the firmware has. Silent, because it runs
 * before the first line, which it is there to draw; `find_screen` says what
 * it found, later.
 */
static struct chosen_mode picked;
static bool mode_named;         /* the command line asked for this one */

static const char *probe_screen(struct screen *s, uint32_t *mode,
                                uint32_t *modes)
{
    struct efi_gop *gop;
    struct efi_gop_mode_info *info;

    s->valid = false;

    if (boot->locate_protocol(&GOP_GUID, NULL, (void **)&gop) != EFI_SUCCESS
        || gop == NULL || gop->mode == NULL || gop->mode->info == NULL) {
        return "the firmware has no graphics output; Kosmos starts without a "
               "screen";
    }

    /*
     * Once, before the loader draws anything: `SetMode` clears the screen,
     * and this function is called again later to fill in the struct the
     * kernel is handed. Choosing twice would be harmless and would clear the
     * loader's own lines off the screen halfway through booting.
     */
    if (picked.modes == 0) {
        choose_mode(gop, &picked);
    }

    info = gop->mode->info;

    switch (info->pixel_format) {
    case PIXEL_RGBX:
        s->red_at = 0, s->green_at = 8, s->blue_at = 16;
        s->red_bits = s->green_bits = s->blue_bits = 8;
        break;

    case PIXEL_BGRX:
        s->blue_at = 0, s->green_at = 8, s->red_at = 16;
        s->red_bits = s->green_bits = s->blue_bits = 8;
        break;

    case PIXEL_BITMASK:
        mask_shape(info->red_mask, &s->red_at, &s->red_bits);
        mask_shape(info->green_mask, &s->green_at, &s->green_bits);
        mask_shape(info->blue_mask, &s->blue_at, &s->blue_bits);
        break;

    default:
        return "the firmware's screen cannot be drawn into directly; Kosmos "
               "starts without one";
    }

    s->addr = gop->mode->frame_buffer_base;
    s->width = info->width;
    s->height = info->height;
    s->pitch = info->pixels_per_scan_line * 4u;
    s->valid = s->addr != 0 && s->width != 0 && s->height != 0;
    *mode = gop->mode->mode;
    *modes = gop->mode->max_mode;
    return NULL;
}

static void find_screen(struct screen *s)
{
    uint32_t mode = 0, modes = 0;
    const char *why = probe_screen(s, &mode, &modes);
    struct line l;

    if (why != NULL) {
        say(why);
        return;
    }

    begin(&l);
    add_text(&l, "the screen: ");
    add_dec(&l, s->width);
    add_text(&l, "x");
    add_dec(&l, s->height);
    add_text(&l, ", ");
    add_dec(&l, s->pitch);
    add_text(&l, " bytes a row, at ");
    add_hex(&l, s->addr, 16);
    add_text(&l, ", mode ");
    add_dec(&l, mode);
    add_text(&l, " of ");
    add_dec(&l, modes);

    /*
     * And whether it was chosen or inherited, which is the difference
     * between a machine at its screen's size and one at whatever its
     * firmware left behind.
     */
    if (mode_named) {
        add_text(&l, ", named on the command line");
    } else if (picked.changed) {
        add_text(&l, ", the largest this firmware offers");
    } else if (picked.modes > 1) {
        add_text(&l, ", already the largest this firmware offers");
    }

    send(&l);
}

/*------------------------------------------------------------------------
 * The loader's own lines on the screen.
 *----------------------------------------------------------------------*/

#define GLYPH_W 8u
#define GLYPH_H 16u

static struct screen shown;     /* found before the first line */
static uint32_t shown_rows;     /* lines drawn so far, wrapping */

static uint32_t channel(uint8_t v, uint8_t at, uint8_t bits)
{
    uint32_t c = bits >= 8 ? (uint32_t)v << (bits - 8)
                           : (uint32_t)v >> (8 - bits);

    return c << at;
}

static uint32_t shade(const struct screen *s, uint8_t r, uint8_t g, uint8_t b)
{
    return channel(r, s->red_at, s->red_bits)
         | channel(g, s->green_at, s->green_bits)
         | channel(b, s->blue_at, s->blue_bits);
}

/*
 * In the lower half, so that it never lands on the firmware console's own
 * text where that one shows, and a whole row each - glyphs and the ground
 * behind them - so nothing the firmware left there reads through. A line
 * wider than the screen goes on in the rows below it; a full half starts
 * again at its top.
 */
static void draw_line(const struct line *l)
{
    const struct screen *s = &shown;
    uint32_t cols, first, rows, ink, paper;
    unsigned i = 0;

    if (!s->valid) {
        return;
    }

    cols = s->width / GLYPH_W;
    first = s->height / 2 / GLYPH_H;
    rows = s->height / GLYPH_H - first;

    if (cols == 0 || rows == 0) {
        return;
    }

    ink = shade(s, 0xE6, 0xED, 0xF3);
    paper = shade(s, 13, 17, 23);       /* the kernel's own ground */

    do {
        uint32_t row = first + shown_rows++ % rows;
        uint32_t col, y, x;

        for (col = 0; col < cols; col++) {
            unsigned cp = i + col < l->n ? l->text[i + col] : ' ';
            unsigned glyph = cp >= 0x20 && cp <= 0x7E ? cp - 0x20 : 0x7F - 0x20;
            const unsigned char *bits = font_8x16 + glyph * GLYPH_H;

            for (y = 0; y < GLYPH_H; y++) {
                uint32_t *p = (uint32_t *)(uintptr_t)
                    (s->addr + (uint64_t)(row * GLYPH_H + y) * s->pitch
                     + (uint64_t)col * GLYPH_W * 4u);

                for (x = 0; x < GLYPH_W; x++) {
                    p[x] = (bits[y] & (0x80u >> x)) ? ink : paper;
                }
            }
        }

        i += cols;
    } while (i < l->n);
}

/*
 * The firmware's text console, made visible the way GRUB makes it: out of
 * graphics mode where the console-control protocol exists, then light grey
 * on black, and cleared. Returns what it had to change, to be said.
 */
static const char *console_ready(void)
{
    struct efi_console_control *control;
    const char *said = NULL;
    uint32_t mode;

    if (boot->locate_protocol(&CONSOLE_CONTROL_GUID, NULL,
                              (void **)&control) == EFI_SUCCESS
        && control != NULL
        && control->get_mode(control, &mode, NULL, NULL) == EFI_SUCCESS
        && mode != CONSOLE_TEXT) {
        said = control->set_mode(control, CONSOLE_TEXT) == EFI_SUCCESS
             ? "the firmware's console was in graphics mode, and is in text "
               "mode now"
             : "the firmware's console is in graphics mode and would not "
               "leave it";
    }

    if (sys->con_out != NULL) {
        sys->con_out->set_attribute(sys->con_out, TEXT_LIGHTGRAY_ON_BLACK);
        sys->con_out->clear_screen(sys->con_out);
    }

    return said;
}

/*------------------------------------------------------------------------
 * The loader.
 *----------------------------------------------------------------------*/

/*
 * The mode the command line named, if the firmware has exactly it. The
 * screen the loader is drawing on is described again afterwards, since it
 * has just moved and changed size underneath.
 */
static void set_named_mode(uint32_t want_w, uint32_t want_h)
{
    struct efi_gop *gop;
    uint32_t i, was_w = 0, was_h = 0;
    struct line l;

    if (boot->locate_protocol(&GOP_GUID, NULL, (void **)&gop) != EFI_SUCCESS
        || gop == NULL || gop->mode == NULL) {
        return;
    }

    for (i = 0; i < gop->mode->max_mode; i++) {
        struct efi_gop_mode_info *info = NULL;
        uint64_t size = 0;
        bool match;

        if (gop->query_mode(gop, i, &size, &info) != EFI_SUCCESS
            || info == NULL || size < sizeof(*info)) {
            continue;
        }

        match = info->width == want_w && info->height == want_h
             && info->pixel_format != PIXEL_BLT_ONLY;
        boot->free_pool(info);

        if (!match) {
            continue;
        }

        if (i != gop->mode->mode && gop->set_mode(gop, i) != EFI_SUCCESS) {
            break;
        }

        was_w = picked.width;
        was_h = picked.height;
        mode_named = true;
        picked.mode = gop->mode->mode;
        picked.width = gop->mode->info->width;
        picked.height = gop->mode->info->height;
        picked.changed = true;

        /* The loader's own surface, which has just moved. */
        shown_rows = 0;
        (void)probe_screen(&shown, &picked.mode, &picked.modes);

        begin(&l);
        add_text(&l, "video=");
        add_dec(&l, want_w);
        add_text(&l, "x");
        add_dec(&l, want_h);
        add_text(&l, " on the command line: mode ");
        add_dec(&l, picked.mode);

        /*
         * And what it was before, which is the mode this loader would have
         * chosen on its own - so one line says both what was asked for and
         * what the firmware's largest is.
         */
        add_text(&l, ", where the largest is ");
        add_dec(&l, was_w);
        add_text(&l, "x");
        add_dec(&l, was_h);
        send(&l);
        return;
    }

    begin(&l);
    add_text(&l, "video=");
    add_dec(&l, want_w);
    add_text(&l, "x");
    add_dec(&l, want_h);
    add_text(&l, " on the command line, and this firmware has no such mode; "
                 "staying as found");
    send(&l);
}

/* Enough of the file to find the header in: it is inside the first 32 KB. */
static uint8_t head[36u * 1024];

EFIAPI
efi_status efi_main(efi_handle image_handle, struct efi_system_table *table)
{
    struct efi_loaded_image *image;
    struct efi_file_system *volume;
    struct efi_file *root, *file;
    struct source src;
    struct place place = { .number = 0 };
    struct kernel k;
    struct screen screen;
    struct line l;
    const char *why;
    efi_status status;
    uint64_t kernel_size, head_bytes, borrowed, disk_size = 0;
    uint64_t disk_at = BELOW_4G, disk_print = 0, tramp_at = BELOW_4G;
    uint64_t mbi_at = BELOW_4G, map_bytes = 0, map_key, descriptor = 0;
    uint64_t map_cap, tramp_bytes, i, page;
    uint64_t before = 0, after = 0, lost = 0;
    uint32_t descriptor_version, mbi_bytes, mbi_pages;
    uint8_t *map = NULL, *rsdp = NULL;
    struct mb2_range *ranges = NULL;
    unsigned ranges_cap, count = 0, cmdline_n = 0, attempt;
    bool rsdp_v2 = false, exited = false;
    char cmdline[CMDLINE_MAX];
    char *before_digits, *after_digits, *lost_digits, *disk_word;
    void *pool;
    struct mbi m;
    const char *console_said;
    bool kernel_checked = false, disk_checked = false;
    uint32_t screen_mode, screen_modes;

    sys = table;
    boot = table->boot;

    /* The five-minute watchdog would reset a machine waiting at a refusal. */
    restart_after(0);

    /* Before the first line, so that the first line can be seen. */
    console_said = console_ready();
    probe_screen(&shown, &screen_mode, &screen_modes);

    begin(&l);
    add_text(&l, "Kosmos's own loader, on ");
    add_text16(&l, table->firmware_vendor);
    add_text(&l, " firmware revision ");
    add_hex(&l, table->firmware_revision, 8);
    send(&l);

    if (console_said != NULL) {
        say(console_said);
    }

    /* The volume this file came from, which is where the kernel is. */
    status = boot->handle_protocol(image_handle, &LOADED_IMAGE_GUID,
                                   (void **)&image);

    if (status != EFI_SUCCESS) {
        return refuse("the firmware will not say where this loader came from",
                      status);
    }

    begin(&l);
    add_text(&l, "this loader: ");
    add_hex(&l, image->image_base, 8);
    add_text(&l, "..");
    add_hex(&l, image->image_base + image->image_bytes, 8);
    add_text(&l, ", where the firmware put it");
    send(&l);

    memset(&src, 0, sizeof(src));
    root = NULL;

    status = boot->handle_protocol(image->device, &FILE_SYSTEM_GUID,
                                   (void **)&volume);

    if (status == EFI_SUCCESS) {
        status = volume->open_volume(volume, &root);
    }

    /*
     * **A stick, or the network.** A loader the firmware fetched over the
     * network sits on a device with no filesystem and the firmware's PXE
     * protocol instead, already started, with the answer that named the
     * boot server in it - and the kernel and the rest are beside this file
     * on that server (`roadmap.md`, the M700 booted over the network).
     */
    if (status == EFI_SUCCESS) {
        src.root = root;
    } else if (boot->handle_protocol(image->device, &PXE_GUID,
                                     (void **)&src.pxe) == EFI_SUCCESS
               && src.pxe != NULL && src.pxe->mode != NULL
               && src.pxe->mode->started) {
        /* The firmware's fetch can stop without returning. */
        over_network = true;
        restart_after(FETCH_SECONDS);

        if (!boot_server(src.pxe->mode, &src.server)) {
            return refuse("booted from the network, and nothing the firmware "
                          "received names a server to fetch the kernel from",
                          EFI_SUCCESS);
        }

        begin(&l);
        add_text(&l, "this loader came over the network: this machine at ");
        add_ip(&l, &src.pxe->mode->station_ip);
        add_text(&l, ", its files from ");
        add_ip(&l, &src.server);
        send(&l);
    } else {
        return refuse("the stick's partition cannot be read as a filesystem, "
                      "and this is not a network boot", status);
    }

    /*
     * The header first, out of a buffer of this loader's own - off the
     * stick as the file's first pages, and over the network as a file of
     * its own (`kosmos.head`, `make netboot`), since TFTP sends a file
     * whole and the kernel's place has to be claimed before anything that
     * size is allocated.
     */
    if (src.root != NULL) {
        choose_place(&src, &place);
        status = open_file(root, place.kernel, &file, &kernel_size);

        if (status != EFI_SUCCESS) {
            return refuse("there is no \\boot\\kosmos.bin on this stick",
                          status);
        }

        /* A place is bigger than the Kosmos in it. */
        if (place.size != 0 && place.size < kernel_size) {
            kernel_size = place.size;
        }

        head_bytes = kernel_size < sizeof(head) ? kernel_size : sizeof(head);
        status = read_all(file, head, head_bytes);
        file->close(file);
    } else {
        status = source_size(&src, NULL, "boot/kosmos.bin", &kernel_size);

        if (status != EFI_SUCCESS) {
            return refuse("the boot server has no boot/kosmos.bin, or will not "
                          "say its size", status);
        }

        status = source_read(&src, NULL, "boot/kosmos.head", head,
                             sizeof(head), &head_bytes);
    }

    if (status != EFI_SUCCESS) {
        return refuse(src.root != NULL ? "the kernel could not be read off "
                                         "the stick"
                                       : "the kernel's header could not be "
                                         "fetched over the network", status);
    }

    why = mb2_image_parse(head, head_bytes, kernel_size, &k.img);

    if (why != NULL) {
        return refuse(why, EFI_SUCCESS);
    }

    k.lo = k.img.load_addr & ~(uint64_t)(PAGE - 1);
    k.hi = ((uint64_t)k.img.bss_end + PAGE - 1) & ~(uint64_t)(PAGE - 1);

    /* Its range, before anything big is allocated. */
    if (!claim_range(k.lo, k.hi, &borrowed, &status)) {
        return refuse("the kernel's memory is not the loader's to give",
                      status);
    }

    begin(&l);
    add_text(&l, "the kernel's place: ");
    add_hex(&l, k.lo, 8);
    add_text(&l, "..");
    add_hex(&l, k.hi, 8);
    add_text(&l, ", ");
    add_dec(&l, (k.hi - k.lo - borrowed) / 1024);
    add_text(&l, " KB claimed now and ");
    add_dec(&l, borrowed / 1024);
    add_text(&l, " KB the firmware's until it lets go");
    send(&l);

    /* The kernel, into two copies with a fingerprint a page. */
    status = boot->allocate_pool(LOADER_DATA, kernel_size, &pool);

    if (status == EFI_SUCCESS) {
        uint64_t got = 0;

        k.a = pool;
        status = source_read(&src, place.kernel, "boot/kosmos.bin",
                             pool, kernel_size, &got);

        if (status == EFI_SUCCESS && got != kernel_size) {
            status = EFI_LOAD_ERROR;    /* it ended before its size */
        }
    }

    if (status != EFI_SUCCESS) {
        return refuse(src.root != NULL ? "the kernel could not be read off "
                                         "the stick"
                                       : "the kernel could not be fetched over "
                                         "the network", status);
    }

    if (src.pxe != NULL) {
        begin(&l);
        add_text(&l, "the kernel: ");
        add_dec(&l, kernel_size / 1024);
        add_text(&l, " KB fetched from ");
        add_ip(&l, &src.server);
        send(&l);
    }

    why = against_build(&src, place.sums, "boot/kosmos.sums",
                        "the kernel", k.a, kernel_size, &kernel_checked);

    if (why != NULL) {
        return refuse(why, EFI_SUCCESS);
    }

    k.pages = ((uint64_t)k.img.load_bytes + PAGE - 1) / PAGE;

    if (boot->allocate_pool(LOADER_DATA, k.pages * PAGE, &pool) != EFI_SUCCESS) {
        return refuse("no memory for a copy of the kernel", EFI_SUCCESS);
    }

    k.copy_a = pool;

    if (boot->allocate_pool(LOADER_DATA, k.pages * PAGE, &pool) != EFI_SUCCESS) {
        return refuse("no memory for a second copy of the kernel", EFI_SUCCESS);
    }

    k.copy_b = pool;

    if (boot->allocate_pool(LOADER_DATA, k.pages * sizeof(uint64_t), &pool)
        != EFI_SUCCESS) {
        return refuse("no memory for the kernel's fingerprints", EFI_SUCCESS);
    }

    k.prints = pool;
    memset(k.copy_a, 0, k.pages * PAGE);
    memcpy(k.copy_a, k.a + k.img.load_offset, k.img.load_bytes);
    memcpy(k.copy_b, k.copy_a, k.pages * PAGE);

    for (page = 0; page < k.pages; page++) {
        k.prints[page] = fingerprint(k.copy_a + page * PAGE, page_bytes(&k, page));
    }

    if (!outside(&k, (uint64_t)(uintptr_t)k.a, kernel_size)
        || !outside(&k, (uint64_t)(uintptr_t)k.copy_a, k.pages * PAGE)
        || !outside(&k, (uint64_t)(uintptr_t)k.copy_b, k.pages * PAGE)
        || !outside(&k, (uint64_t)(uintptr_t)k.prints, k.pages * 8)) {
        return refuse("the firmware gave the loader memory inside the kernel's "
                      "range", EFI_SUCCESS);
    }

    begin(&l);
    add_text(&l, "the kernel: ");
    add_dec(&l, k.img.load_bytes / 1024);
    add_text(&l, " KB in two copies, ");
    add_dec(&l, k.pages);
    add_text(&l, " pages fingerprinted, entry ");
    add_hex(&l, k.img.entry, 8);
    send(&l);

    /* The disk, below 4 GB because a module's addresses are 32 bits - a
     * stick's only: over the network `/Home` is the stick's partition. */
    if (src.root != NULL
        && open_file(root, u"\\boot\\disk.img", &file, &disk_size) == EFI_SUCCESS
        && disk_size > 0) {
        status = boot->allocate_pages(ALLOCATE_MAX_ADDRESS, LOADER_DATA,
                                      (disk_size + PAGE - 1) / PAGE, &disk_at);

        if (status == EFI_SUCCESS) {
            status = read_all(file, (uint8_t *)(uintptr_t)disk_at, disk_size);
        }

        file->close(file);

        if (status != EFI_SUCCESS) {
            return refuse("the disk image could not be read off the stick",
                          status);
        }

        if (!outside(&k, disk_at, disk_size)) {
            return refuse("the firmware put the disk inside the kernel's range",
                          EFI_SUCCESS);
        }

        disk_print = fingerprint((uint8_t *)(uintptr_t)disk_at, disk_size);

        why = against_build(&src, u"\\boot\\disk.sums", "boot/disk.sums",
                            "the disk", (const uint8_t *)(uintptr_t)disk_at,
                            disk_size, &disk_checked);

        if (why != NULL) {
            return refuse(why, EFI_SUCCESS);
        }

        begin(&l);
        add_text(&l, "the disk: ");
        add_hex(&l, disk_at, 8);
        add_text(&l, "..");
        add_hex(&l, disk_at + disk_size, 8);
        add_text(&l, ", ");
        add_dec(&l, disk_size / 1024);
        add_text(&l, " KB");
        send(&l);
    } else {
        disk_size = 0;
        say(src.root != NULL
            ? "no \\boot\\disk.img on this stick; Kosmos keeps /home in memory"
            : "no disk over the network; Kosmos finds /Home on a disk "
              "of the machine's");
    }

    /* The command line, and four fields filled in as the facts arrive. */
    if (!read_cmdline(&src, cmdline, CMDLINE_MAX, &cmdline_n)) {
        begin(&l);
        add_text(&l, "the command line: ");
        add_text(&l, "boot/kosmos.cmdline");
        send(&l);
        return refuse("the command line is longer than the 384 "
                      "characters the loader reads; a line cut short would "
                      "lose the words at its end, /Home's among them",
                      EFI_BUFFER_TOO_SMALL);
    }
    cmdline[cmdline_n] = '\0';

    if (src.root == NULL) {
        begin(&l);
        add_text(&l, "the command line: ");
        add_text(&l, "boot/kosmos.cmdline");
        add_text(&l, ", ");
        add_dec(&l, cmdline_n);
        add_text(&l, " characters");
        send(&l);
    }

    /*
     * **And a mode it may name**, before the screen is described to the
     * kernel. Read here because this is where the command line first
     * exists: the mode was chosen before the loader's first line, which is
     * the right moment for the default and too early for a file that has
     * not been opened yet. So a named mode changes the screen under the
     * loader's own lines, which is the rarer case and worth the flicker.
     */
    {
        uint32_t want_w = 0, want_h = 0;

        if (wanted_mode(cmdline, &want_w, &want_h)) {
            set_named_mode(want_w, want_h);
        }
    }

    if (cmdline_n > 0) {
        append(cmdline, &cmdline_n, " ");
    }

    append(cmdline, &cmdline_n, "kosmos-boot/before=");
    before_digits = cmdline + cmdline_n;
    append(cmdline, &cmdline_n, "00000 kosmos-boot/after=");
    after_digits = cmdline + cmdline_n;
    append(cmdline, &cmdline_n, "00000 kosmos-boot/lost=");
    lost_digits = cmdline + cmdline_n;
    append(cmdline, &cmdline_n, "00000 kosmos-boot/disk=");
    disk_word = cmdline + cmdline_n;
    append(cmdline, &cmdline_n, disk_size > 0 ? "same" : "none");

    /* Whether every file it read was held to the build's sums: a difference
     * never reaches the kernel, so this is `same`, or `none` for a stick
     * with a file that carried no sums. */
    append(cmdline, &cmdline_n, " kosmos-boot/build=");
    append(cmdline, &cmdline_n,
           kernel_checked && (disk_size == 0 || disk_checked) ? "same" : "none");

    /* And where it was read from, for the kernel's line about it. */
    append(cmdline, &cmdline_n, " kosmos-boot/from=");
    append(cmdline, &cmdline_n, src.root != NULL ? "stick" : "network");

    /* Which place, and whether a new one was given up on, for `updated`. */
    if (place.number != 0) {
        append(cmdline, &cmdline_n, place.number == 1 ? " kosmos-boot/place=1"
                                                      : " kosmos-boot/place=2");
        append(cmdline, &cmdline_n, new_one ? " kosmos-boot/new=1"
                                    : place.back ? " kosmos-boot/new=back" : "");
        append(cmdline, &cmdline_n, place.careful ? " kosmos-boot/start=careful" : "");
    }

    find_screen(&screen);

    /* ACPI's root pointer, the newer revision first (`acpi.c`'s preference). */
    for (i = 0; i < table->table_entries; i++) {
        if (same_guid(&table->tables[i].guid, &ACPI_20_GUID)) {
            rsdp = table->tables[i].table;
            rsdp_v2 = true;
            break;
        }

        if (rsdp == NULL && same_guid(&table->tables[i].guid, &ACPI_10_GUID)) {
            rsdp = table->tables[i].table;
        }
    }

    if (rsdp == NULL) {
        say("the firmware lists no ACPI tables; Kosmos will see one processor");
    }

    /* The trampoline, on its own page below 4 GB. */
    tramp_bytes = (uint64_t)(efi_trampoline_end - efi_trampoline_start);
    status = boot->allocate_pages(ALLOCATE_MAX_ADDRESS, LOADER_CODE, 1,
                                  &tramp_at);

    if (status != EFI_SUCCESS || tramp_bytes > PAGE - 64
        || !outside(&k, tramp_at, PAGE)) {
        return refuse("no page below 4 GB for the jump into the kernel",
                      status);
    }

    memcpy((void *)(uintptr_t)tramp_at, efi_trampoline_start, tramp_bytes);

    /*
     * Room for the memory map, sized now and with slack, because nothing may
     * be allocated between the last GetMemoryMap and ExitBootServices - an
     * allocation is a change to the map that call is checked against.
     */
    if (boot->get_memory_map(&map_bytes, NULL, &map_key, &descriptor,
                             &descriptor_version) != EFI_BUFFER_TOO_SMALL
        || descriptor < EFI_DESCRIPTOR_MIN) {
        return refuse("the firmware will not describe its memory", EFI_SUCCESS);
    }

    ranges_cap = (unsigned)(map_bytes / descriptor) + 64u;
    map_cap = (uint64_t)ranges_cap * descriptor;

    if (boot->allocate_pool(LOADER_DATA, map_cap, &pool) != EFI_SUCCESS) {
        return refuse("no memory for the memory map", EFI_SUCCESS);
    }

    map = pool;

    if (boot->allocate_pool(LOADER_DATA, (uint64_t)ranges_cap * sizeof(*ranges),
                            &pool) != EFI_SUCCESS) {
        return refuse("no memory for the memory map", EFI_SUCCESS);
    }

    ranges = pool;
    mbi_bytes = 1024u + CMDLINE_MAX + 24u * ranges_cap;
    mbi_pages = (mbi_bytes + PAGE - 1) / PAGE;
    status = boot->allocate_pages(ALLOCATE_MAX_ADDRESS, LOADER_DATA, mbi_pages,
                                  &mbi_at);

    if (status != EFI_SUCCESS) {
        return refuse("no memory below 4 GB for the information structure",
                      status);
    }

    if (!outside(&k, (uint64_t)(uintptr_t)map, map_cap)
        || !outside(&k, (uint64_t)(uintptr_t)ranges,
                    (uint64_t)ranges_cap * sizeof(*ranges))
        || !outside(&k, mbi_at, (uint64_t)mbi_pages * PAGE)) {
        return refuse("the firmware gave the loader memory inside the kernel's "
                      "range", EFI_SUCCESS);
    }

    /*
     * **The first check**, after every file read and every allocation. A page
     * wrong in one copy is repaired from the other and counted; it is said
     * while it can be.
     */
    before = mend_copies(&k, &lost);
    digits5(before_digits, before);

    begin(&l);

    if (before == 0 && lost == 0) {
        add_text(&l, "both copies of the kernel are the file, page for page");
    } else {
        add_dec(&l, before);
        add_text(&l, " pages of the kernel changed in memory and were repaired, ");
        add_dec(&l, lost);
        add_text(&l, " could not be");
    }

    send(&l);

    begin(&l);
    add_text(&l, "handing over: entry ");
    add_hex(&l, k.img.entry, 8);
    add_text(&l, ", information at ");
    add_hex(&l, mbi_at, 8);
    add_text(&l, ", trampoline at ");
    add_hex(&l, tramp_at, 8);
    send(&l);

    /*
     * ExitBootServices, until the map it is given is the current one. The
     * specification allows the first call to fail when the map changed after
     * GetMemoryMap - printing the line above can do that - and then only
     * GetMemoryMap and ExitBootServices may be called again, which is all
     * this loop does.
     */
    restart_after(0);

    for (attempt = 0; attempt < 8 && !exited; attempt++) {
        map_bytes = map_cap;
        status = boot->get_memory_map(&map_bytes, map, &map_key, &descriptor,
                                      &descriptor_version);

        if (status != EFI_SUCCESS) {
            break;
        }

        count = efi_map_convert(map, map_bytes, descriptor, ranges, ranges_cap);

        if (count > ranges_cap) {
            break;
        }

        mbi_begin(&m, (uint8_t *)(uintptr_t)mbi_at, mbi_pages * PAGE);
        mbi_cmdline(&m, cmdline);

        if (disk_size > 0) {
            mbi_module(&m, (uint32_t)disk_at, (uint32_t)(disk_at + disk_size),
                       "disk.img");
        }

        mbi_mmap(&m, ranges, count);

        if (screen.valid) {
            mbi_framebuffer(&m, screen.addr, screen.pitch, screen.width,
                            screen.height, screen.red_at, screen.red_bits,
                            screen.green_at, screen.green_bits,
                            screen.blue_at, screen.blue_bits);
        }

        mbi_efi64(&m, (uint64_t)(uintptr_t)table);

        if (rsdp != NULL) {
            mbi_acpi(&m, rsdp_v2, rsdp, rsdp_v2 ? 36u : 20u);
        }

        if (mbi_end(&m) == 0) {
            break;
        }

        console_up = false;
        status = boot->exit_boot_services(image_handle, map_key);
        exited = status == EFI_SUCCESS;
    }

    if (!exited) {
        if (attempt == 0) {
            return refuse("the memory map could not be turned into the "
                          "kernel's", status);
        }

        for (;;) {
            /* The firmware is half gone and nothing can be said. */
        }
    }

    /*
     * **With the firmware gone**: the copies checked again, the kernel copied
     * into its place - the borrowed pages are nobody's now - its tail zeroed,
     * and every page of it checked against the fingerprints. Anything
     * repaired or lost goes into the command line the structure already
     * holds, the first tag, so its text begins sixteen bytes in.
     */
    after = mend_copies(&k, &lost);
    memcpy((void *)(uintptr_t)k.img.load_addr, k.copy_a, k.img.load_bytes);
    memset((void *)(uintptr_t)k.img.load_end, 0,
           (uint64_t)k.img.bss_end - k.img.load_end);
    after += mend_placed(&k, &lost);

    {
        char *text = (char *)(uintptr_t)mbi_at + 16;

        digits5(text + (after_digits - cmdline), after);
        digits5(text + (lost_digits - cmdline), lost);

        if (disk_size > 0
            && fingerprint((uint8_t *)(uintptr_t)disk_at, disk_size)
               != disk_print) {
            memcpy(text + (disk_word - cmdline), "diff", 4);
        }
    }

    ((void (*)(uint32_t, uint32_t))(uintptr_t)tramp_at)((uint32_t)mbi_at,
                                                        k.img.entry);

    for (;;) {
    }
}
