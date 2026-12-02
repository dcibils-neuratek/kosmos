/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * An Intel adapter's firmware, sent and booted (`intelfw.h`; Linux 6.12's
 * `btintel.c`, `btintel_bootloader_setup` and what it calls).
 */

#include <string.h>

#include "intelfw.h"

#define FW_VARIANT_BOOTLOADER   0x06u
#define FW_VARIANT_OPERATIONAL  0x23u
#define HW_PLATFORM_INTEL       0x37u

/* Intel Read Boot Params' return parameters, after the status: Linux's
 * 23-byte `struct intel_boot_params` less its first byte (`btintel.h`):
 * OTP format, content and patch, the device revision (le16), six locks
 * and flags, the OTP's address, the minimum build's three bytes, then
 * `limited_cce` and `unlocked_state`. */
#define BOOT_PARAMS_RET         22u
#define BOOT_DEV_REVID          3u      /* le16 */
#define BOOT_LIMITED_CCE        20u

/*
 * **linux-firmware's links** (`WHENCE`): a name the chip asks for that is
 * not a file of its own, and the file it is. Every variant-19 name is the
 * AX201's one pair.
 */
static const struct {
    const char *from;
    const char *to;
} links[] = {
    { "intel/ibt-19-0-0",   "intel/ibt-19-0-4" },
    { "intel/ibt-19-0-1",   "intel/ibt-19-0-4" },
    { "intel/ibt-19-0-3",   "intel/ibt-19-0-4" },
    { "intel/ibt-19-16-4",  "intel/ibt-19-0-4" },
    { "intel/ibt-19-32-0",  "intel/ibt-19-0-4" },
    { "intel/ibt-19-32-1",  "intel/ibt-19-0-4" },
    { "intel/ibt-19-32-4",  "intel/ibt-19-0-4" },
    { "intel/ibt-19-240-1", "intel/ibt-19-0-4" },
    { "intel/ibt-19-240-4", "intel/ibt-19-0-4" },
};

static uint16_t le16(const uint8_t *p)
{
    return (uint16_t)(p[0] | p[1] << 8);
}

static uint32_t le32(const uint8_t *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16
         | (uint32_t)p[3] << 24;
}

/* A small, bounded text builder for names and lines. */
struct text {
    char  *at;
    size_t room;
    size_t used;
};

static void put(struct text *t, const char *s)
{
    while (*s != '\0' && t->used + 1u < t->room) {
        t->at[t->used++] = *s++;
    }
    t->at[t->used] = '\0';
}

static void put_dec(struct text *t, unsigned long v)
{
    char digits[24];
    unsigned n = 0;

    do {
        digits[n++] = (char)('0' + v % 10u);
        v /= 10u;
    } while (v != 0 && n < sizeof(digits));

    while (n > 0 && t->used + 1u < t->room) {
        t->at[t->used++] = digits[--n];
    }
    t->at[t->used] = '\0';
}

static void put_hex(struct text *t, unsigned long v, unsigned width)
{
    static const char hex[] = "0123456789abcdef";
    unsigned i;

    put(t, "0x");
    for (i = width; i > 0 && t->used + 1u < t->room; i--) {
        t->at[t->used++] = hex[(v >> (4u * (i - 1u))) & 0xFu];
    }
    t->at[t->used] = '\0';
}

static struct text text_on(char *at, size_t room)
{
    struct text t = { at, room, 0 };

    if (room != 0) {
        at[0] = '\0';
    }
    return t;
}

void intelfw_out_clear(struct intelfw_out *out)
{
    memset(out, 0, sizeof(*out));
    out->bootloader = -1;
}

bool intelfw_variant_known(uint8_t hw_variant)
{
    switch (hw_variant) {
    case 0x11:      /* JfP */
    case 0x12:      /* ThP */
    case 0x13:      /* HrP: the AX201 */
    case 0x14:      /* CcP: the AX200 */
        return true;
    default:
        /* SfP and WsP (0x0b, 0x0c) name their files by the device
         * revision instead, and nothing here has one: not yet. */
        return false;
    }
}

bool intelfw_file_name(const struct hci_intel_version *v, const char *suffix,
                       char *out, size_t room)
{
    char base[40];
    struct text t = text_on(base, sizeof(base));
    struct text o;
    const char *name = base;
    size_t i;

    if (!intelfw_variant_known(v->hw_variant) || room == 0) {
        return false;
    }

    put(&t, "intel/ibt-");
    put_dec(&t, v->hw_variant);
    put(&t, "-");
    put_dec(&t, v->hw_revision);
    put(&t, "-");
    put_dec(&t, v->fw_revision);

    for (i = 0; i < sizeof(links) / sizeof(links[0]); i++) {
        if (strcmp(links[i].from, base) == 0) {
            name = links[i].to;
            break;
        }
    }

    o = text_on(out, room);
    put(&o, name);
    put(&o, ".");
    put(&o, suffix);
    return o.used + 1u < room;
}

bool intelfw_boot_params(const uint8_t *file, size_t size, uint32_t *address,
                         uint8_t *build_num, uint8_t *build_ww,
                         uint8_t *build_yy)
{
    size_t at = INTELFW_RSA_HEADER;

    /* The commands after the header, walked by their own lengths: Linux
     * walks from the file's first byte, through the header as though it
     * were commands, which lands on the same command for these files; the
     * header is no command, so this begins after it. */
    while (at + 3u <= size) {
        uint16_t opcode = le16(file + at);
        uint8_t plen = file[at + 2];

        if (at + 3u + plen > size) {
            return false;
        }

        if (opcode == INTEL_WRITE_BOOT_PARAMS && plen >= 7u) {
            *address = le32(file + at + 3);
            *build_num = file[at + 7];
            *build_ww = file[at + 8];
            *build_yy = file[at + 9];
            return true;
        }

        at += 3u + plen;
    }

    return false;
}

static void fail(struct intelfw *f, struct intelfw_out *out, const char *why)
{
    struct text t = text_on(f->why, sizeof(f->why));
    struct text s = text_on(out->say, sizeof(out->say));

    put(&t, why);
    f->state = INTELFW_FAILED;
    put(&s, "Intel firmware not loaded: ");
    put(&s, why);
    out->bootloader = 0;
}

static void command(struct intelfw_out *out, uint16_t opcode,
                    const uint8_t *params, unsigned length)
{
    out->command = true;
    out->opcode = opcode;
    out->length = (uint8_t)length;

    if (length != 0) {
        memcpy(out->params, params, length);
    }
}

void intelfw_start(struct intelfw *f, intelfw_find find,
                   struct intelfw_out *out)
{
    memset(f, 0, sizeof(*f));
    f->find = find;
    f->state = INTELFW_VERSION;
    intelfw_out_clear(out);
    command(out, HCI_INTEL_READ_VERSION, NULL, 0);
}

/*
 * **The next Secure Send**: a piece of at most 252 bytes of the part being
 * sent, after its fragment type; and when the data's run is done, the next
 * run - whole commands, until their length is a multiple of four
 * (`btintel_download_firmware_payload`). False when the file has all gone.
 */
static bool next_fragment(struct intelfw *f, struct intelfw_out *out)
{
    static const unsigned starts[3] = { 0u, INTELFW_CSS_HEADER,
                                        INTELFW_CSS_HEADER + INTELFW_PKEY + 4u };
    static const unsigned lengths[3] = { INTELFW_CSS_HEADER, INTELFW_PKEY,
                                         INTELFW_SIGNATURE };
    static const uint8_t types[3] = { 0x00u, 0x03u, 0x02u };
    uint8_t type;
    size_t end, n;

    for (;;) {
        if (f->part < 3u) {
            end = starts[f->part] + lengths[f->part];

            if (f->at < starts[f->part]) {
                f->at = starts[f->part];
            }

            if (f->at >= end) {
                f->part++;
                continue;
            }
            type = types[f->part];
        } else {
            if (f->part == 3u) {
                f->part = 4u;
                f->at = INTELFW_RSA_HEADER;
                f->run_end = f->at;
            }

            if (f->at >= f->run_end) {
                size_t run = f->at, len = 0;

                if (f->at >= f->size) {
                    return false;
                }

                /* Whole commands until the run is four-byte aligned. */
                do {
                    if (run + len + 3u > f->size) {
                        return false;
                    }
                    len += 3u + f->file[run + len + 2u];
                } while (len % 4u != 0);

                if (run + len > f->size) {
                    return false;
                }
                f->run_end = run + len;
            }

            end = f->run_end;
            type = 0x01u;
        }

        n = end - f->at;
        if (n > INTELFW_FRAGMENT) {
            n = INTELFW_FRAGMENT;
        }

        out->command = true;
        out->opcode = INTEL_SECURE_SEND;
        out->length = (uint8_t)(n + 1u);
        out->params[0] = type;
        memcpy(out->params + 1, f->file + f->at, n);
        f->at += n;
        return true;
    }
}

/* Read Version answered: in its bootloader, the boot params next; running
 * already, the setup is done. */
static void version_answered(struct intelfw *f, const struct hci_answer *a,
                             unsigned long now_ms, struct intelfw_out *out)
{
    struct text s = text_on(out->say, sizeof(out->say));
    (void)now_ms;

    if (!hci_decode_intel_version(a, &f->version)) {
        fail(f, out, "Intel Read Version gave no version it could read");
        return;
    }

    if (f->version.hw_platform != HW_PLATFORM_INTEL) {
        fail(f, out, "not an Intel Bluetooth platform");
        return;
    }

    if (f->state == INTELFW_VERSION_AGAIN) {
        if (f->version.fw_variant != FW_VARIANT_OPERATIONAL) {
            fail(f, out, "it booted, and is still not running its firmware");
            return;
        }

        f->state = INTELFW_DONE;
        put(&s, "Intel firmware running: build ");
        put_dec(&s, f->version.fw_build_num);
        put(&s, ", week ");
        put_dec(&s, f->version.fw_build_ww);
        put(&s, " of 20");
        put_dec(&s, f->version.fw_build_yy);
        put(&s, ", loaded in ");
        put_dec(&s, now_ms - f->since_ms);
        put(&s, " ms");
        return;
    }

    if (f->version.fw_variant == FW_VARIANT_OPERATIONAL) {
        /* Running since an earlier start: as Linux does when the version
         * is the file's, it is used as it is. */
        f->state = INTELFW_DONE;
        put(&s, "Intel firmware already running: build ");
        put_dec(&s, f->version.fw_build_num);
        put(&s, ", week ");
        put_dec(&s, f->version.fw_build_ww);
        put(&s, " of 20");
        put_dec(&s, f->version.fw_build_yy);
        return;
    }

    if (f->version.fw_variant != FW_VARIANT_BOOTLOADER) {
        fail(f, out, "neither in its bootloader nor running");
        return;
    }

    if (!intelfw_variant_known(f->version.hw_variant)) {
        fail(f, out, "a hardware variant this stack does not load");
        return;
    }

    f->since_ms = now_ms;
    f->state = INTELFW_BOOT_PARAMS;
    out->bootloader = 1;
    command(out, INTEL_READ_BOOT_PARAMS, NULL, 0);
}

static void boot_params_answered(struct intelfw *f, const struct hci_answer *a,
                                 struct intelfw_out *out)
{
    struct text s = text_on(out->say, sizeof(out->say));
    uint8_t num, ww, yy;

    if (!a->complete || a->status != 0 || a->ret_length != BOOT_PARAMS_RET) {
        fail(f, out, "Intel Read Boot Params was refused or the wrong size");
        return;
    }

    f->dev_revid = le16(a->ret + BOOT_DEV_REVID);

    if (a->ret[BOOT_LIMITED_CCE] != 0) {
        fail(f, out, "its bootloader does not answer every fragment");
        return;
    }

    if (!intelfw_file_name(&f->version, "sfi", f->name, sizeof(f->name))) {
        fail(f, out, "no file name for its version");
        return;
    }

    f->file = f->find != NULL ? f->find(f->name, &f->size) : NULL;

    if (f->file == NULL) {
        struct text t = text_on(f->why, sizeof(f->why));

        fail(f, out, "");
        t = text_on(f->why, sizeof(f->why));
        put(&t, f->name);
        put(&t, " is not carried");
        s = text_on(out->say, sizeof(out->say));
        put(&s, "Intel firmware not loaded: ");
        put(&s, f->why);
        return;
    }

    if (f->size < INTELFW_RSA_HEADER
        || !intelfw_boot_params(f->file, f->size, &f->boot_address, &num, &ww,
                                &yy)) {
        fail(f, out, "the firmware file is not one it can send");
        return;
    }

    /* Within the console's 160 characters, "bluetooth: " included. */
    put(&s, "Intel variant ");
    put_dec(&s, f->version.hw_variant);
    put(&s, " revision ");
    put_dec(&s, f->dev_revid);
    put(&s, " in its bootloader: sending ");
    put(&s, f->name);
    put(&s, ", build ");
    put_dec(&s, num);
    put(&s, " week ");
    put_dec(&s, ww);
    put(&s, " of 20");
    put_dec(&s, yy);
    put(&s, ", ");
    put_dec(&s, f->size);
    put(&s, " bytes, boot at ");
    put_hex(&s, f->boot_address, 8);

    {
        char ddc[48];

        if (intelfw_file_name(&f->version, "ddc", ddc, sizeof(ddc))) {
            f->ddc = f->find(ddc, &f->ddc_size);
        }
    }

    f->state = INTELFW_SENDING;
    f->part = 0;
    f->at = 0;
    (void)next_fragment(f, out);
}

/* The next DDC entry as Intel Write DDC, or the version asked again. Each
 * entry is a length, then that many bytes: an ID and its value. */
static void next_ddc(struct intelfw *f, struct intelfw_out *out)
{
    if (f->ddc != NULL && f->ddc_at < f->ddc_size) {
        unsigned n = (unsigned)f->ddc[f->ddc_at] + 1u;

        if (f->ddc_at + n <= f->ddc_size) {
            command(out, INTEL_WRITE_DDC, f->ddc + f->ddc_at, n);
            f->ddc_at += n;
            return;
        }
        f->ddc_at = f->ddc_size;    /* a broken entry ends the file */
    }

    f->state = INTELFW_VERSION_AGAIN;
    command(out, HCI_INTEL_READ_VERSION, NULL, 0);
}

bool intelfw_answered(struct intelfw *f, const struct hci_answer *a,
                      unsigned long now_ms, struct intelfw_out *out)
{
    intelfw_out_clear(out);

    switch (f->state) {
    case INTELFW_VERSION:
    case INTELFW_VERSION_AGAIN:
        if (a->opcode != HCI_INTEL_READ_VERSION) {
            return false;
        }
        version_answered(f, a, now_ms, out);
        return true;

    case INTELFW_BOOT_PARAMS:
        if (a->opcode != INTEL_READ_BOOT_PARAMS) {
            return false;
        }
        boot_params_answered(f, a, out);
        return true;

    case INTELFW_SENDING:
        if (a->opcode != INTEL_SECURE_SEND) {
            return false;
        }

        if (a->status != 0) {
            fail(f, out, "the bootloader refused a fragment");
            return true;
        }

        f->fragments++;

        if (!next_fragment(f, out)) {
            f->state = INTELFW_LOADING;
            f->wait_ms = now_ms;
        }
        return true;

    case INTELFW_DDC:
        if (a->opcode != INTEL_WRITE_DDC) {
            return false;
        }
        /* The chip works without its DDC: a refusal is not a failure,
         * as Linux treats one. */
        next_ddc(f, out);
        return true;

    default:
        return false;
    }
}

bool intelfw_event(struct intelfw *f, const struct hci_event *e,
                   unsigned long now_ms, struct intelfw_out *out)
{
    intelfw_out_clear(out);
    (void)now_ms;

    if (e->code != INTEL_VENDOR_EVENT || e->length < 1u) {
        return false;
    }

    if (f->state == INTELFW_LOADING && e->params[0] == INTEL_EVENT_LOADED) {
        /* intel_secure_send_result: result, opcode, status. */
        if (e->length != 5u || e->params[1] != 0) {
            fail(f, out, "the bootloader refused the firmware");
            return true;
        }

        {
            uint8_t reset[8] = { 0x00, 0x01, 0x00, 0x01, 0, 0, 0, 0 };

            reset[4] = (uint8_t)f->boot_address;
            reset[5] = (uint8_t)(f->boot_address >> 8);
            reset[6] = (uint8_t)(f->boot_address >> 16);
            reset[7] = (uint8_t)(f->boot_address >> 24);
            command(out, INTEL_RESET, reset, sizeof(reset));
            out->no_answer = true;
        }

        f->state = INTELFW_BOOTING;
        f->wait_ms = now_ms;
        return true;
    }

    /* A result before the last fragment went: only a refusal can come
     * early, and nothing more will be taken. */
    if (f->state == INTELFW_SENDING && e->params[0] == INTEL_EVENT_LOADED) {
        if (e->length == 5u && e->params[1] != 0) {
            fail(f, out, "the bootloader refused the firmware");
        }
        return true;
    }

    if (f->state == INTELFW_BOOTING && e->params[0] == INTEL_EVENT_BOOTUP) {
        if (e->length != 7u) {
            return true;
        }

        out->bootloader = 0;
        f->state = INTELFW_DDC;
        f->ddc_at = 0;
        next_ddc(f, out);
        return true;
    }

    /* Intel's other vendor events - diagnostics - while loading: taken,
     * so the ordinary stack does not count them as unasked. */
    return f->state != INTELFW_DONE && f->state != INTELFW_FAILED
        && f->state != INTELFW_IDLE;
}

void intelfw_tick(struct intelfw *f, unsigned long now_ms,
                  struct intelfw_out *out)
{
    intelfw_out_clear(out);

    if (f->state == INTELFW_LOADING
        && now_ms - f->wait_ms > INTELFW_LOAD_MS) {
        fail(f, out, "the bootloader did not say it took the firmware "
                     "within five seconds");
    } else if (f->state == INTELFW_BOOTING
               && now_ms - f->wait_ms > INTELFW_BOOT_MS) {
        fail(f, out, "it did not boot its firmware within a second");
    }
}
