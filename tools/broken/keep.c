/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Good inputs for `tools/test_broken.c`, from the readers' own tests.
 *
 * `tools/broken/keepcc` builds a test so that its calls to the functions
 * named below come here first. Each input goes into $KEEP_INTO/READER/, named
 * after its bytes, and then on to the reader.
 */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include "../../user/servers/wifi/station.h"

#define MOST        (4u << 20)
#define STREAM_MOST 65536u

static void keep(const char *reader, const void *bytes, size_t n)
{
    const char *into = getenv("KEEP_INTO");
    char path[1024];
    uint64_t hash = 0xcbf29ce484222325ull;

    if (into == NULL || bytes == NULL || n == 0 || n > MOST) return;

    for (size_t i = 0; i < n; i++) hash = (hash ^ ((const uint8_t *)bytes)[i]) * 0x100000001b3ull;

    snprintf(path, sizeof path, "%s/%s", into, reader);
    mkdir(path, 0755);
    snprintf(path, sizeof path, "%s/%s/%016llx", into, reader, (unsigned long long)hash);

    FILE *f = fopen(path, "wb");

    if (f == NULL) return;
    fwrite(bytes, 1, n, f);
    fclose(f);
}

/* A conversation, one input: each piece after its length. */
struct stream { const char *reader; size_t n; uint8_t bytes[STREAM_MOST]; };

static struct stream talks[3], flows[8];

static void talk_end(struct stream *s)
{
    if (s->n > 0) keep(s->reader, s->bytes, s->n);
    s->n = 0;
}

static void end_all(void)
{
    for (unsigned i = 0; i < 3; i++) talk_end(&talks[i]);
    for (unsigned i = 0; i < 8; i++) talk_end(&flows[i]);
}

static struct stream *talk(unsigned which, const char *reader)
{
    static bool asked;

    if (!asked) atexit(end_all);
    asked = true;
    talks[which].reader = reader;
    return &talks[which];
}

static void talk_add(struct stream *s, const uint8_t *head, size_t heads, const void *bytes, size_t n)
{
    if (s->n + 2 + heads + n > STREAM_MOST || heads + n > 0xffff) return;

    uint8_t *p = s->bytes + s->n;

    p[0] = (uint8_t)(heads + n);
    p[1] = (uint8_t)((heads + n) >> 8);
    memcpy(p + 2, head, heads);
    if (n > 0) memcpy(p + 2 + heads, bytes, n);
    s->n += 2 + heads + n;
}

/* Bytes given to `who` in pieces that mean nothing by themselves, joined. */
static void flow(const char *reader, const void *who, const void *bytes, size_t n)
{
    static const void *whose[8];
    static unsigned next;
    unsigned i = 0;

    talk(0, "bluetooth");
    while (i < 8 && whose[i] != who) i++;

    if (i == 8) {
        i = next++ % 8;
        talk_end(&flows[i]);
        whose[i] = who;
        flows[i].reader = reader;
    }

    struct stream *s = &flows[i];

    if (s->n + n > 8192) talk_end(s);
    if (n > STREAM_MOST) return;
    memcpy(s->bytes + s->n, bytes, n);
    s->n += n;
}

/* KEEP(reader, the function, what it returns, its parameters, the input, its length, its arguments) */
#define KEEP(reader, name, ret, params, bytes, n, args) \
    ret name params; ret keep_##name params; \
    ret keep_##name params { keep(reader, bytes, n); return name args; }
#define FLOW(reader, name, ret, params, who, bytes, n, args) \
    ret name params; ret keep_##name params; \
    ret keep_##name params { flow(reader, who, bytes, n); return name args; }
#define KEEP_VOID(reader, name, params, bytes, n, args) \
    void name params; void keep_##name params; \
    void keep_##name params { keep(reader, bytes, n); name args; }

typedef const uint8_t *in;

KEEP_VOID("usb_config", usb_decode_config, (in b, unsigned n, void *o), b, n, (b, n, o))
KEEP_VOID("usb_config", usb_decode_ecm, (in b, unsigned n, void *o), b, n, (b, n, o))
KEEP_VOID("usb_config", usb_decode_vendor_bulk, (in b, unsigned n, void *o), b, n, (b, n, o))
KEEP_VOID("usb_config", btusb_decode_config, (in b, unsigned n, uint16_t v, void *o), b, n, (b, n, v, o))
KEEP("usb_config", usb_decode_hid_interfaces, unsigned, (in b, unsigned n, void *o, unsigned m), b, n, (b, n, o, m))
KEEP_VOID("usb_mouse", usb_decode_mouse_report, (in b, unsigned n, void *o), b, n, (b, n, o))
KEEP_VOID("usb_mouse", usb_decode_keyboard_report, (in b, unsigned n, void *o), b, n, (b, n, o))
KEEP_VOID("usb_mouse", usb_decode_media_report, (in b, unsigned n, void *o), b, n, (b, n, o))
KEEP("usb_keys", usb_decode_keys, unsigned, (in b, unsigned n, in w, unsigned wn, void *o, unsigned m), b, n, (b, n, w, wn, o, m))
KEEP("usb_mac", usb_decode_mac, bool, (in b, unsigned n, uint8_t *o), b, n, (b, n, o))
KEEP_VOID("usb_notify", usb_decode_notify, (in b, unsigned n, void *o), b, n, (b, n, o))
KEEP_VOID("uvc_config", uvc_decode_config, (in b, unsigned n, void *o), b, n, (b, n, o))
KEEP_VOID("uac_config", uac_decode_config, (in b, unsigned n, void *o), b, n, (b, n, o))
KEEP_VOID("midi_config", midi_decode_config, (in b, unsigned n, void *o), b, n, (b, n, o))
KEEP("storage", bot_status_of, int, (in b, unsigned n, uint32_t t, uint32_t l, uint32_t *r), b, n, (b, n, t, l, r))
KEEP("storage", scsi_sense, bool, (in b, unsigned n, void *o), b, n, (b, n, o))

KEEP("wifi_frame", ieee80211_parse_header, int, (in b, unsigned n, struct ieee80211_hdr *o), b, n, (b, n, o))
KEEP("wifi_frame", ieee80211_parse_rsn, int, (in b, unsigned n, struct ieee80211_rsn *o), b, n, (b, n, o))
KEEP("wifi_frame", ieee80211_parse_beacon, int, (in b, unsigned n, int s, struct ieee80211_bss *o), b, n, (b, n, s, o))
KEEP("wifi_frame", ieee80211_parse_auth, int, (in b, unsigned n, struct ieee80211_auth *o), b, n, (b, n, o))
KEEP("wifi_frame", ieee80211_parse_assoc_resp, int, (in b, unsigned n, struct ieee80211_assoc_resp *o), b, n, (b, n, o))
KEEP("wifi_frame", ieee80211_to_ethernet, int, (uint8_t *o, unsigned r, in b, unsigned n, unsigned *l), b, n, (o, r, b, n, l))

KEEP("iwx_firmware", iwx_firmware_read, int, (in b, size_t n, void *o), b, n, (b, n, o))
KEEP("dns", dns_read_header, bool, (in b, unsigned n, void *o), b, n, (b, n, o))
KEEP("dns", dns_read_name, bool, (in b, unsigned n, unsigned a, char *o, unsigned r, unsigned *x), b, n, (b, n, a, o, r, x))
KEEP("probe", netprobe_heard, int, (void *p, in b, unsigned n, uint8_t *r, unsigned *l), b, n, (p, b, n, r, l))
KEEP("smb_rpc", smb_rpc_answer, int, (const void *s, in b, size_t n, size_t *u, uint8_t *o, size_t r, size_t *m), b, n, (s, b, n, u, o, r, m))
KEEP("irc", irc_parse, int, (const char *b, size_t n, void *o), b, n, (b, n, o))
KEEP("irc", irc_reader_feed, size_t, (void *r, const char *b, size_t n), b, n, (r, b, n))
KEEP("irc", irc_format, size_t, (const char *b, size_t n, char *o, void *r, size_t m, size_t *c), b, n, (b, n, o, r, m, c))
KEEP("zrle", gfx_zrle_decode, size_t, (in b, size_t n, uint32_t *d, size_t p, unsigned w, unsigned h, const void *f, unsigned e, const char **y), b, n, (b, n, d, p, w, h, f, e, y))
KEEP("gunzip", kosmos_gunzip, int, (in b, size_t n, void *w, void *p, void *u, size_t *o), b, n, (b, n, w, p, u, o))
KEEP("gunzip", kosmos_inflate, int, (in b, size_t n, void *w, uint8_t *d, size_t c, size_t *o), b, n, (b, n, w, d, c, o))
FLOW("icy", icy_take, size_t, (void *s, in b, size_t n, uint8_t *o), s, b, n, (s, b, n, o))
FLOW("ssh", ssh_conn_input, void, (void *c, in b, size_t n), c, b, n, (c, b, n))
FLOW("ssh", ssh_input, void, (void *c, in b, size_t n), c, b, n, (c, b, n))
FLOW("terminal", vt_input, void, (void *v, in b, size_t n), v, b, n, (v, b, n))
KEEP("mail", mime_parse, int, (void *m, in b, size_t n), b, n, (m, b, n))
KEEP("exif", gfx_exif_read, int, (in b, size_t n, void *o, const char **y), b, n, (b, n, o, y))
KEEP("exif", gfx_exif_read_tiff, int, (in b, size_t n, size_t a, void *o, const char **y), b, n, (b, n, a, o, y))
KEEP("svg", svg_parse, int, (const char *b, size_t n, void *o, void *e), b, n, (b, n, o, e))
KEEP("glb", k3d_glb_read, bool, (in b, size_t n, const void *m, unsigned c, void *o, const char **y), b, n, (b, n, m, c, o, y))
KEEP("tile", mvt_decode, int, (void *t, in b, size_t n), b, n, (t, b, n))
KEEP("tiles", pmt_open, int, (void *a, in b, size_t n, void *g), b, n, (a, b, n, g))
KEEP("elf", elfimage_size, const char *, (in b, size_t n, const void *w, size_t *l), b, n, (b, n, w, l))
KEEP("elf", elfimage_plan, const char *, (in b, size_t n, uint64_t f, const void *w, void *p), b, n, (b, n, f, w, p))
KEEP("keyring", keyfile_open, int, (in k, uint8_t *b, size_t n, void *r, size_t m, size_t *c, uint32_t *x), b, n, (k, b, n, r, m, c, x))
KEEP("keyring", lockfile_read, int, (in b, size_t n, void *o), b, n, (b, n, o))
KEEP("display", edid_decode, int, (in b, size_t n, void *o), b, n, (b, n, o))
KEEP("smbios", smbios_entry, bool, (in b, size_t n, void *o), b, n, (b, n, o))
KEEP("smbios", smbios_system, bool, (in b, size_t n, void *o), b, n, (b, n, o))

/* ---- And the conversations. ---- */

static const void *last_acl;

void classic_start(void *c, uint16_t l, uint16_t p); void keep_classic_start(void *c, uint16_t l, uint16_t p);
void keep_classic_start(void *c, uint16_t l, uint16_t p)
{
    talk_end(talk(0, "bluetooth"));
    classic_start(c, l, p);
}

bool classic_pair(void *c, in a, void *o); bool keep_classic_pair(void *c, in a, void *o);
bool keep_classic_pair(void *c, in a, void *o)
{
    talk_add(talk(0, "bluetooth"), (uint8_t[]){ 1, a[0], a[1], a[2], a[3], a[4], a[5], 0 }, 8, NULL, 0);
    return classic_pair(c, a, o);
}

bool le_pair(void *l, in a, uint8_t r, void *o); bool keep_le_pair(void *l, in a, uint8_t r, void *o);
bool keep_le_pair(void *l, in a, uint8_t r, void *o)
{
    talk_add(talk(0, "bluetooth"), (uint8_t[]){ 1, a[0], a[1], a[2], a[3], a[4], a[5], 1 }, 8, NULL, 0);
    return le_pair(l, a, r, o);
}

bool hci_decode_event(in b, unsigned n, void *o); bool keep_hci_decode_event(in b, unsigned n, void *o);
bool keep_hci_decode_event(in b, unsigned n, void *o)
{
    keep("hci_events", b, n);
    talk_add(talk(0, "bluetooth"), (uint8_t[]){ 4 }, 1, b, n);
    return hci_decode_event(b, n, o);
}

bool le_acl(void *l, in b, unsigned n, void *o); bool keep_le_acl(void *l, in b, unsigned n, void *o);
bool keep_le_acl(void *l, in b, unsigned n, void *o)
{
    talk_add(talk(0, "bluetooth"), (uint8_t[]){ 2 }, 1, b, n);
    last_acl = b;
    return le_acl(l, b, n, o);
}

void classic_acl(void *c, in b, unsigned n, void *o); void keep_classic_acl(void *c, in b, unsigned n, void *o);
void keep_classic_acl(void *c, in b, unsigned n, void *o)
{
    if (last_acl != b) talk_add(talk(0, "bluetooth"), (uint8_t[]){ 2 }, 1, b, n);
    last_acl = NULL;
    classic_acl(c, b, n, o);
}

void uvc_assembly_init(void *a, uint8_t *f, uint32_t c, uint32_t e);
void keep_uvc_assembly_init(void *a, uint8_t *f, uint32_t c, uint32_t e);
void keep_uvc_assembly_init(void *a, uint8_t *f, uint32_t c, uint32_t e)
{
    talk_end(talk(1, "uvc_payloads"));
    uvc_assembly_init(a, f, c, e);
}

int uvc_payload(void *a, in b, unsigned n); int keep_uvc_payload(void *a, in b, unsigned n);
int keep_uvc_payload(void *a, in b, unsigned n)
{
    talk_add(talk(1, "uvc_payloads"), NULL, 0, b, n);
    return uvc_payload(a, b, n);
}

void keep_station_init(struct station *s, const struct station_config *c, const struct wpa_crypto *k);
void keep_station_init(struct station *s, const struct station_config *c, const struct wpa_crypto *k)
{
    talk_end(talk(2, "station"));
    station_init(s, c, k);
}

void keep_station_step(struct station *s, const struct station_event *e, struct station_out *o);
void keep_station_step(struct station *s, const struct station_event *e, struct station_out *o)
{
    static const uint8_t kinds[] = { [STATION_EV_SCAN] = 0, [STATION_EV_CONNECT] = 1,
                                     [STATION_EV_DISCONNECT] = 2, [STATION_EV_FRAME] = 3,
                                     [STATION_EV_EAPOL] = 4, [STATION_EV_TIMER] = 5 };
    uint8_t head[2] = { kinds[e->kind], e->channel };

    if (e->kind == STATION_EV_CONNECT) {
        if (e->secured) head[0] |= 8;
        talk_add(talk(2, "station"), head, 2, e->ssid, e->ssid_length);
    } else {
        talk_add(talk(2, "station"), head, 2, e->data, e->data != NULL ? e->length : 0);
    }
    station_step(s, e, o);
}
