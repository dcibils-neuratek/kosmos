/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Every reader `tools/test_broken.c` breaks, called as Kosmos calls it.
 * What it writes goes into rooms that end at an unreadable page, and what it
 * points at is looked at.
 */
#include <string.h>

#include "broken.h"
#include "worlds.h"

#include "../../hal/pc/smbios_decode.h"
#include "../../user/drivers/bluetooth/classic.h"
#include "../../user/drivers/bluetooth/gap_decode.h"
#include "../../user/drivers/bluetooth/hci_decode.h"
#include "../../user/drivers/bluetooth/le.h"
#include "../../user/drivers/net/iwx_decode.h"
#include "../../user/drivers/usb/btusb_decode.h"
#include "../../user/drivers/usb/midi_decode.h"
#include "../../user/drivers/usb/storage_decode.h"
#include "../../user/drivers/usb/uac_decode.h"
#include "../../user/drivers/usb/usb_decode.h"
#include "../../user/drivers/usb/uvc_decode.h"
#include "../../user/include/elfimage.h"
#include "../../user/include/ssh.h"
#include "../../user/include/vt.h"
#include "../../user/include/wireguard.h"
#include "../../user/kits/3d/k3d_glb.h"
#include "../../user/kits/compress/gzip.h"
#include "../../user/kits/display/edid.h"
#include "../../user/kits/ftp/ftp.h"
#include "../../user/kits/gfx/exif.h"
#include "../../user/kits/gfx/pack.h"
#include "../../user/kits/gfx/picture_decode.h"
#include "../../user/kits/gfx/zrle.h"
#include "../../user/kits/irc/irc.h"
#include "../../user/kits/mail/mime.h"
#include "../../user/kits/map/mvt.h"
#include "../../user/kits/map/pmtiles.h"
#include "../../user/kits/network/httpc.h"
#include "../../user/kits/network/icy.h"
#include "../../user/kits/partition/partition.h"
#include "../../user/kits/svg/svg_core.h"
#include "../../user/kits/xml/xml.h"
#include "../../user/servers/dnsmsg.h"
#include "../../user/servers/exfat_decode.h"
#include "../../user/servers/fat_decode.h"
#include "../../user/servers/hfsplus_decode.h"
#include "../../user/servers/keyfile.h"
#include "../../user/servers/netprobe.h"
#include "../../user/servers/smbrpc.h"
#include "../../user/servers/wifi/ieee80211.h"
#include "../../user/servers/wifi/station.h"

#define ROOM(type) ((type *)broken_room(sizeof(type)))
#define LEN(a)     (sizeof(a) / sizeof *(a))

/* ---- USB: what a device says it is, and what it sends. ---- */

static void usb_config(const uint8_t *in, size_t n)
{
    struct usb_hid_interface *hid = broken_room(8 * sizeof *hid);
    unsigned length = (unsigned)n;

    usb_decode_config(in, length, ROOM(struct usb_config));
    usb_decode_ecm(in, length, ROOM(struct usb_ecm));
    usb_decode_vendor_bulk(in, length, ROOM(struct usb_vendor_bulk));
    usb_decode_hid_interfaces(in, length, hid, 8);
    btusb_decode_config(in, length, USB_VENDOR_BROADCOM, ROOM(struct usb_bluetooth));
}

static void usb_mouse(const uint8_t *in, size_t n)
{
    struct usb_mouse_report *layout = ROOM(struct usb_mouse_report);

    usb_decode_mouse_report(in, (unsigned)n, layout);
    usb_decode_keyboard_report(in, (unsigned)n, ROOM(struct usb_keyboard_report));

    struct usb_media_report *media = ROOM(struct usb_media_report);
    struct usb_media_held *was = ROOM(struct usb_media_held);
    struct usb_key_change *keys = broken_room(16 * sizeof *keys);

    usb_decode_media_report(in, (unsigned)n, media);
    memset(was, 0, sizeof *was);
    usb_decode_media_changes(media, in, (unsigned)(n < 16 ? n : 16), was, keys, 16);
}

static void usb_keys(const uint8_t *in, size_t n)
{
    struct usb_key_change *out = broken_room(16 * sizeof *out);
    size_t half = n / 2;

    usb_decode_keys(in, (unsigned)half, in + half, (unsigned)(n - half), out, 16);
}

static void usb_mac(const uint8_t *in, size_t n)
{
    usb_decode_mac(in, (unsigned)n, broken_room(6));
}

static void usb_notify(const uint8_t *in, size_t n)
{
    usb_decode_notify(in, (unsigned)n, ROOM(struct usb_notify));
}

static void uvc_config(const uint8_t *in, size_t n)
{
    struct uvc_camera *c = ROOM(struct uvc_camera);

    uvc_decode_config(in, (unsigned)n, c);
    uvc_find_frame(c, 0, 640, 480);
    uvc_pick_alternate(c, 1024);
}

static void uvc_payloads(const uint8_t *in, size_t n)
{
    struct uvc_assembly *a = ROOM(struct uvc_assembly);
    const uint8_t *p;
    size_t at = 0, length;

    uvc_assembly_init(a, broken_room(4096), 4096, 0);

    while ((p = broken_piece(in, n, &at, &length)) != NULL) uvc_payload(a, p, (unsigned)length);
}

static void uac_config(const uint8_t *in, size_t n)
{
    struct uac_device *d = ROOM(struct uac_device);
    struct uac_setup *setup = ROOM(struct uac_setup);
    uint32_t rate;

    uac_decode_config(in, (unsigned)n, d);
    uac_pick(d, false, 44100, &rate);
    uac_pick(d, true, 48000, &rate);
    uac_kind(d);

    for (unsigned s = 1; s < 3; s++) uac_fu_request(d, s, (enum uac_attribute)s, false, 1, setup);
}

static void midi_config(const uint8_t *in, size_t n)
{
    midi_decode_config(in, (unsigned)n, ROOM(struct usb_midi));
}

static void storage(const uint8_t *in, size_t n)
{
    uint32_t left;
    struct scsi_sense *sense = ROOM(struct scsi_sense);

    bot_status_of(in, (unsigned)n, 1, 512, &left);
    if (scsi_sense(in, (unsigned)n, sense)) scsi_not_supported(sense);
}

/* ---- Bluetooth: a session's events and frames, in order. ---- */

static void bluetooth(const uint8_t *in, size_t n)
{
    static const uint8_t own[6] = { 1, 2, 3, 4, 5, 6 }, seed[32] = { 7 };
    struct classic *c = ROOM(struct classic);
    struct le *l = ROOM(struct le);
    struct classic_out *out = ROOM(struct classic_out);
    uint8_t *packet = broken_room(1100);
    const uint8_t *p;
    size_t at = 0, length;
    struct hci_event e;
    struct hci_answer a;
    struct hci_acl acl;

    memset(c, 0, sizeof *c);
    memset(l, 0, sizeof *l);
    classic_start(c, 1021, 8);
    le_start(l, own, 251, 4, c, seed);

    while ((p = broken_piece(in, n, &at, &length)) != NULL) {
        if (length < 1) continue;
        classic_out_clear(out);

        if (p[0] == 1 && length == 8) {
            uint8_t address[6];

            memcpy(address, p + 1, 6);
            if (p[7] != 0) le_pair(l, address, 1, out);
            else classic_pair(c, address, out);
        } else if (p[0] == 2) {
            hci_decode_acl(p + 1, (unsigned)length - 1, &acl);
            if (!le_acl(l, p + 1, (unsigned)length - 1, out)) classic_acl(c, p + 1, (unsigned)length - 1, out);
        } else if (p[0] == 4 && hci_decode_event(p + 1, (unsigned)length - 1, &e)) {
            if (hci_decode_answer(&e, &a)) {
                le_answered(l, &a, out);
                classic_answered(c, &a, out);
            } else if (!le_event(l, &e, out)) {
                classic_event(c, &e, out);
            }
        }

        while (classic_next_acl(c, packet, 1100) != 0) {}
        while (le_next_acl(l, packet, 1100) != 0) {}
    }
}

static void found(void *ctx, const struct gap_found *f)
{
    (void)ctx;
    broken_look(f, sizeof *f);
    gap_kind(f);
}

static void hci_events(const uint8_t *in, size_t n)
{
    struct hci_event e;
    struct hci_answer a;
    struct hci_version v;
    struct hci_intel_version iv;
    struct hci_buffers b;
    uint8_t eight[8], status, address[6];

    if (!hci_decode_event(in, (unsigned)n, &e)) return;

    gap_decode_inquiry(&e, found, NULL);
    gap_decode_advertising(&e, found, NULL);
    gap_decode_remote_name(&e, address, broken_room(GAP_NAME_BYTES));
    gap_decode_inquiry_complete(&e, &status);

    if (!hci_decode_answer(&e, &a)) return;

    hci_decode_version(&a, &v);
    hci_decode_address(&a, eight);
    hci_decode_features(&a, eight);
    hci_decode_buffers(&a, &b);
    hci_decode_intel_version(&a, &iv);
}

/* ---- Wi-Fi: frames anybody nearby can send. ---- */

static void wifi_frame(const uint8_t *in, size_t n)
{
    unsigned length = (unsigned)n, took;
    uint8_t *out = broken_room(4096);

    ieee80211_parse_header(in, length, ROOM(struct ieee80211_hdr));
    ieee80211_parse_rsn(in, length, ROOM(struct ieee80211_rsn));
    ieee80211_parse_beacon(in, length, -40, ROOM(struct ieee80211_bss));
    ieee80211_parse_auth(in, length, ROOM(struct ieee80211_auth));
    ieee80211_parse_assoc_resp(in, length, ROOM(struct ieee80211_assoc_resp));
    ieee80211_parse_leave(in, length, ROOM(struct ieee80211_leave));
    ieee80211_asks_ht(in, length);
    ieee80211_to_ethernet(out, 4096, in, length, &took);
}

/* No secrets here: what a frame says is looked at whether its check held or not. */
static void fake_ptk(const uint8_t *pmk, const uint8_t *aa, const uint8_t *spa,
                     const uint8_t *anonce, const uint8_t *snonce, bool sha256, uint8_t *out)
{
    (void)sha256;
    broken_look(pmk, EAPOL_PMK);
    broken_look(aa, 6);
    broken_look(spa, 6);
    broken_look(anonce, EAPOL_NONCE);
    broken_look(snonce, EAPOL_NONCE);
    memset(out, 0, EAPOL_PTK);
}

static void fake_mic(const uint8_t *kck, const uint8_t *frame, unsigned length, uint8_t *out)
{
    broken_look(kck, 16);
    broken_look(frame, length);
    memset(out, 0, EAPOL_MIC);
}

static bool fake_unwrap(const uint8_t *kek, const uint8_t *in, unsigned length, uint8_t *out)
{
    broken_look(kek, 16);
    broken_look(in, length);
    if (length < 8) return false;
    memcpy(out, in + 8, length - 8);
    return true;
}

static void station(const uint8_t *in, size_t n)
{
    static const struct station_config config = {
        .addr = { 0x02, 0x00, 0x00, 0xAA, 0xBB, 0xCC },
        .rates = { 0x82, 0x84, 0x8B, 0x96, 0x0C, 0x12, 0x18, 0x24, 0x30, 0x48, 0x60, 0x6C },
        .rate_count = 12, .channels = { 1, 6, 11 }, .channel_count = 3,
        .dwell = 50, .auth_timeout = 100, .assoc_timeout = 100, .handshake_timeout = 1000,
        .tries = 3, .ht = { .capabilities = 0x012C, .ampdu = 0x17, .streams = 2 },
    };
    static const struct wpa_crypto crypto = { .ptk = fake_ptk, .mic_sha1 = fake_mic, .mic_cmac = fake_mic, .unwrap = fake_unwrap };
    struct station *s = ROOM(struct station);
    struct station_out *out = ROOM(struct station_out);
    struct station_event e;
    const uint8_t *p;
    size_t at = 0, length;
    uint64_t now = 1000;

    station_init(s, &config, &crypto);

    /* Each piece: the kind, the channel, then a frame or the network's name. */
    while ((p = broken_piece(in, n, &at, &length)) != NULL) {
        if (length < 2) continue;

        memset(&e, 0, sizeof e);
        e.now = now += 60;
        e.rssi = -50;
        e.channel = p[1];
        e.data = p + 2;
        e.length = (unsigned)length - 2;

        switch (p[0] & 7) {
        case 0: e.kind = STATION_EV_SCAN; break;
        case 1:
            e.kind = STATION_EV_CONNECT;
            e.secured = (p[0] & 8) != 0;
            e.ssid_length = e.length > sizeof e.ssid ? (unsigned)sizeof e.ssid : e.length;
            memcpy(e.ssid, e.data, e.ssid_length);
            break;
        case 2: e.kind = STATION_EV_DISCONNECT; break;
        case 4:
            e.kind = STATION_EV_EAPOL;
            memcpy(e.from, s->bss.bssid, sizeof e.from);
            break;
        case 5: e.kind = STATION_EV_TIMER; break;
        default: e.kind = STATION_EV_FRAME; break;
        }

        station_step(s, &e, out);
    }
}

static void iwx_firmware(const uint8_t *in, size_t n)
{
    struct iwx_firmware *f = ROOM(struct iwx_firmware);

    if (iwx_firmware_read(in, n, f) == 0) iwx_firmware_api(f, 3);
}

/* ---- The network. ---- */

static void dns(const uint8_t *in, size_t n)
{
    struct dns_header *h = ROOM(struct dns_header);
    struct dns_record *r = ROOM(struct dns_record);
    char *name = broken_room(256);
    unsigned len = (unsigned)n, at = 12;
    uint16_t type, class;

    dns_skip_name(in, len, 12);
    if (!dns_read_header(in, len, h)) return;

    for (unsigned i = 0; i < h->questions; i++) {
        if (!dns_read_question(in, len, &at, name, 256, &type, &class)) return;
    }
    for (unsigned i = 0; i < (unsigned)h->answers + h->authorities + h->additionals; i++) {
        unsigned next;

        if (!dns_read_record(in, len, &at, r)) return;
        broken_look(in + r->data, r->length);
        dns_read_name(in, len, r->data, name, 256, &next);
    }
}

static void probe(const uint8_t *in, size_t n)
{
    static const enum netprobe_kind kinds[] = { NETPROBE_NAME, NETPROBE_HOST, NETPROBE_LEASE };
    unsigned length;

    for (unsigned i = 0; i < LEN(kinds); i++) {
        struct netprobe p = {
            .kind = kinds[i], .mac = { 0x52, 0x54, 0, 1, 2, 3 }, .router_mac = { 0x52, 0x55, 10, 0, 2, 2 },
            .router_known = true, .address = { 10, 0, 2, 15 }, .router = { 10, 0, 2, 2 },
            .dns = { 10, 0, 2, 3 }, .host = { 1, 1, 1, 1 }, .port = 443, .name = "kosmos.test",
            .name_length = 11, .id = 0x1234,
        };

        netprobe_heard(&p, in, (unsigned)n, broken_room(1514), &length);
    }
}

static void smb_rpc(const uint8_t *in, size_t n)
{
    static const struct smb_rpc_share shares[] = { { .name = "Home", .comment = "Files" } };
    int unknown = 0;
    struct smb_rpc_server s = { .pipe = 0, .hostname = "KOSMOS", .shares = shares, .count = 1,
                                .user = "guest", .unknown = &unknown };
    uint8_t *out = broken_room(4096);
    size_t used, made;

    for (int pipe = 0; pipe < 3; pipe++) {
        s.pipe = pipe;
        if (smb_rpc_answer(&s, in, n, &used, out, 4096, &made) == 0 && made <= 4096) broken_look(out, made);
    }
}

struct wire { const uint8_t *in; size_t n, at; };

static long http_write(void *user, const void *p, size_t n)
{
    (void)user;
    (void)p;
    return (long)n;
}

static long http_read(void *user, void *buf, size_t max)
{
    struct wire *w = user;
    size_t left = w->n - w->at;

    if (left == 0) return -1;
    if (max > left) max = left;
    if (max > 700) max = 700;
    memcpy(buf, w->in + w->at, max);
    w->at += max;
    return (long)max;
}

/* The Compress Kit's one inflater, which a whole process shares. */
struct gunzip_work *kosmos_inflater(void)
{
    static struct gunzip_work work;

    return &work;
}

static void http(const uint8_t *in, size_t n)
{
    struct wire w = { in, n, 0 };
    struct httpc_io io = { &w, http_write, http_read };
    struct httpc *h = ROOM(struct httpc);
    size_t len;

    httpc_init(h, io, "kosmos.test", 1u << 20);
    httpc_get(h, "/");
    for (unsigned i = 0; i < 100000 && httpc_step(h) == 0; i++) {}
    if (httpc_header(h, "Content-Type", &len) != NULL) broken_look(httpc_header(h, "Content-Type", &len), len);
    if (h->body != NULL) broken_look(h->body, h->body_len);
    httpc_free(h);
}

static void icy(const uint8_t *in, size_t n)
{
    struct icy *s = ROOM(struct icy);
    uint8_t *out = broken_room(n);
    size_t every = n > 0 ? 1 + in[0] : 1;

    icy_begin(s, every);
    for (size_t at = 0; at < n; at += 97) icy_take(s, in + at, n - at < 97 ? n - at : 97, out);
    broken_look(s->title, strlen(s->title));
}

static void irc(const uint8_t *in, size_t n)
{
    struct irc_reader *r = ROOM(struct irc_reader);
    struct irc_msg *m = ROOM(struct irc_msg);
    struct irc_run *runs = broken_room(64 * sizeof *runs);
    char *line = broken_room(IRC_WIRE_MAX + 2), *text = broken_room(3 * (IRC_WIRE_MAX + 2));
    const char *bytes = (const char *)in, *a, *b, *c;
    size_t an, bn, cn, count;
    long len;

    irc_reader_init(r);

    for (size_t at = 0; at < n;) {
        size_t took = irc_reader_feed(r, bytes + at, n - at);

        at += took;
        len = irc_reader_line(r, line);
        if (len < 0 && took == 0) break;
        if (len < 0) continue;

        if (irc_parse(line, (size_t)len, m) != IRC_OK) continue;
        irc_source(line, (size_t)len, &a, &an, &b, &bn, &c, &cn);
        irc_format(line, (size_t)len, text, runs, 64, &count);
        irc_to_utf8(line, (size_t)len, text);
        irc_ctcp(line, (size_t)len, &a, &an, &b, &bn);
        irc_isupport(line, (size_t)len, broken_room(64), text, IRC_WIRE_MAX);
        break;
    }
}

static void ftp(const uint8_t *in, size_t n)
{
    struct ftp_reader *r = ROOM(struct ftp_reader);
    struct ftp_reply *reply = ROOM(struct ftp_reply);
    struct ftp_fact *f = ROOM(struct ftp_fact);
    const char *text = (const char *)in, *line;
    uint8_t *address = broken_room(4);
    size_t at = 0, len;
    uint16_t port;
    uint64_t when;
    int got;

    ftp_reader_init(r);
    for (size_t to = 0; to < n;) {
        long took = ftp_reader_feed(r, in + to, n - to, reply, &got);

        if (took <= 0) break;
        to += (size_t)took;
    }

    ftp_parse_epsv(text, n, &port);
    ftp_parse_pasv(text, n, address, &port);
    ftp_parse_pwd(text, n, broken_room(200), 200);
    ftp_parse_time(text, n, &when);

    while (ftp_next_line(text, n, &at, &line, &len, 1) > 0) {
        if (ftp_parse_mlsx(line, len, f) == FTP_OK) broken_look(f->name, f->name_n);
        if (ftp_parse_list(line, len, 1767000000, f) == FTP_OK) broken_look(f->name, f->name_n);
    }
}

static void ssh_out(void *ctx, const uint8_t *b, size_t n) { (void)ctx; broken_look(b, n); }
static void ssh_random(void *ctx, void *out, size_t n) { (void)ctx; memset(out, 0x42, n); }
static int  ssh_sign(void *ctx, const uint8_t *d, size_t n, uint8_t sig[64])
{
    (void)ctx;
    broken_look(d, n);
    memset(sig, 1, 64);
    return 0;
}
static int  ssh_key(void *ctx, const uint8_t pub[32]) { (void)ctx; broken_look(pub, 32); return 1; }
static void ssh_closed(void *ctx, unsigned r, const char *why) { (void)ctx; (void)r; broken_look(why, strlen(why)); }
static int  ssh_said(void *ctx, const struct ssh_event *e) { (void)ctx; broken_look(e, sizeof *e); return 1; }

static void ssh(const uint8_t *in, size_t n)
{
    static const uint8_t pub[32] = { 9 };
    struct ssh_io io = { NULL, ssh_out, ssh_random, ssh_sign, ssh_key, ssh_out, ssh_closed };
    struct ssh_conn *c = ROOM(struct ssh_conn);

    for (int role = 0; role < 2; role++) {
        ssh_conn_init(c, role, &io, pub, ssh_said, NULL);
        for (size_t at = 0; at < n; at += 1000) ssh_conn_input(c, in + at, n - at < 1000 ? n - at : 1000);
    }
}

static void wire_out(void *ctx, const uint8_t *b, size_t n) { (void)ctx; broken_look(b, n); }

static void wireguard(const uint8_t *in, size_t n)
{
    struct wg *wg = ROOM(struct wg);
    struct wg_config config;
    struct wg_io io = { .to_peer = wire_out, .to_tunnel = wire_out, .random = ssh_random };
    struct wg_now now = { 0 };
    const uint8_t *p;
    uint8_t from[6] = { 10, 0, 2, 2, 1, 1 };
    size_t at = 0, length;

    memset(&config, 0, sizeof config);
    memset(config.private_key, 3, 32);
    wg_public_key(config.private_key, config.peer_public);
    config.allowed_n = 1;
    config.allowed[0].version = 4;
    if (wg_init(wg, &config, &io, now) != 0) return;

    while ((p = broken_piece(in, n, &at, &length)) != NULL) {
        wg_from_peer(wg, now, p, length, from, sizeof from);
        wg_from_tunnel(wg, now, p, length);
    }
    wg_clear(wg);
}

static void terminal(const uint8_t *in, size_t n)
{
    struct vt *vt = ROOM(struct vt);
    size_t bytes = vt_memsize_lines(30, 100, 50);
    void *mem = broken_room(bytes);
    uint8_t *reply = broken_room(256);

    if (vt_init_lines(vt, mem, bytes, 30, 100, 24, 80, 50) != 0) return;

    vt_input(vt, in, n / 2);
    vt_resize(vt, 30, 100);
    vt_input(vt, in + n / 2, n - n / 2);
    vt_resize(vt, 5, 9);
    vt_input(vt, in, n);
    vt_reply(vt, reply, 256);
    for (int row = 0; row < 5; row++) broken_look(vt_row(vt, row), 9 * sizeof(struct vt_cell));
}

static void zrle(const uint8_t *in, size_t n)
{
    static const struct gfx_pack_format screen = {
        .bpp = 32, .rmax = 255, .gmax = 255, .bmax = 255, .rshift = 16, .gshift = 8,
    };
    const char *why;

    gfx_zrle_decode(in, n, broken_room(100 * 70 * 4), 100, 100, 70, &screen, 24, &why);
}

/* ---- Disks and sticks. ---- */

static void fat(const uint8_t *in, size_t n)
{
    struct fat_volume *v = ROOM(struct fat_volume);
    struct fat_names *names = ROOM(struct fat_names);
    struct exfat_set *set = ROOM(struct exfat_set);
    struct fat_dirent *d = ROOM(struct fat_dirent);
    const char *why;

    /* A boot sector, then a folder's entries. */
    if (n < 512) return;

    bool ex = exfat_volume_from(in, 512, v, &why);

    if (!ex && !fat_volume_from(in, 512, v, &why)) return;

    uint32_t sector, offset, next;
    uint8_t *entry = broken_room(32);

    fat_names_clear(names);
    exfat_set_clear(set);

    for (size_t at = 512; at + 32 <= n; at += 32) {
        memcpy(entry, in + at, 32);
        enum fat_step s = ex ? exfat_dirent_step(v, entry, set, d) : fat_dirent_step(v, entry, names, d);

        if (s == FAT_STEP_ENTRY) {
            broken_look(d->name, strlen(d->name));
            if (fat_entry_place(v, d->first_cluster, &sector, &offset)) fat_link_at(v, entry, &next);
            fat_cluster_sector(v, d->first_cluster);
        }
    }
}

struct image { const uint8_t *in; size_t n; };

static bool image_read(void *ctx, uint64_t offset, unsigned bytes, uint8_t *to)
{
    const struct image *i = ctx;

    if (offset > i->n || bytes > i->n - offset) return false;
    memcpy(to, i->in + offset, bytes);
    return true;
}

static struct hfsplus_found *kept;
static unsigned kept_n;

static bool hfs_each(void *ctx, const struct hfsplus_found *f)
{
    (void)ctx;
    if (kept_n < 32) kept[kept_n++] = *f;
    return true;
}

static void hfsplus(const uint8_t *in, size_t n)
{
    struct image i = { in, n };
    struct hfsplus_mount *m = ROOM(struct hfsplus_mount);
    uint8_t *cat = broken_room(HFSPLUS_NODE_MOST), *ext = broken_room(HFSPLUS_NODE_MOST);
    uint8_t *bytes = broken_room(8192);
    const char *why;
    uint64_t took;
    bool more;

    kept = broken_room(32 * sizeof *kept);
    kept_n = 0;

    if (!hfsplus_mount(m, image_read, &i, cat, ext, &why)) return;

    hfsplus_volume_name(m, broken_room(HFSPLUS_NAME_BYTES), HFSPLUS_NAME_BYTES);
    hfsplus_list(m, 2, 0, hfs_each, NULL, &more);

    for (unsigned k = 0, had = kept_n; k < had; k++) {
        hfsplus_read(m, &kept[k].e, 0, 8192, bytes, &took);
        hfsplus_list(m, kept[k].e.id, 0, hfs_each, NULL, &more);
    }
    hfsplus_resolve(m, "Notes/Deep/letter.txt", kept);
}

static bool block_read(void *ctx, uint64_t lba, uint32_t count, uint8_t *into)
{
    const struct image *i = ctx;

    if (lba > i->n / 512 || count > i->n / 512 - lba) return false;
    memcpy(into, i->in + lba * 512, (size_t)count * 512);
    return true;
}

/* The checks a table carries, made right again so what is behind them is read. */
static void seal(uint8_t *b, size_t n)
{
    static const size_t heads[] = { 512, 0 };

    for (unsigned h = 0; h < 2; h++) {
        size_t at = h == 0 ? heads[0] : n / 512 * 512 - 512;

        if (n < 1024 || at + 512 > n || memcmp(b + at, "EFI PART", 8) != 0) continue;

        uint8_t *p = b + at;
        uint64_t lba = 0;
        uint32_t size, count, each;

        memcpy(&size, p + 12, 4);
        memcpy(&lba, p + 72, 8);
        memcpy(&count, p + 80, 4);
        memcpy(&each, p + 84, 4);

        uint64_t bytes = (uint64_t)count * each;

        if (lba < n / 512 && bytes <= n - lba * 512) {
            uint32_t crc = part_crc32(0, b + lba * 512, (size_t)bytes);

            memcpy(p + 88, &crc, 4);
        }
        if (size >= 92 && size <= 512) {
            uint32_t crc;

            memset(p + 16, 0, 4);
            crc = part_crc32(0, p, size);
            memcpy(p + 16, &crc, 4);
        }
    }
}

static void partitions(const uint8_t *in, size_t n)
{
    struct part_table *t = ROOM(struct part_table);
    size_t bytes = part_scratch_bytes(512, 128 * 128);
    uint8_t *scratch = broken_room(bytes), *copy = broken_room(n);
    struct image i = { copy, n };
    struct part_disk disk = { 512, n / 512, block_read, &i };
    struct part_span *spans = broken_room(8 * sizeof *spans);

    memcpy(copy, in, n);

    for (int sealed = 0; sealed < 2; sealed++) {
        if (sealed) seal(copy, n);
        if (part_read(&disk, scratch, bytes, t) == 0) part_free(t, 1, spans, 8);
    }
}

/* ---- Files. ---- */

static int nowhere(void *user, const uint8_t *b, size_t n)
{
    size_t *all = user;

    broken_look(b, n);
    *all += n;
    return *all < (8u << 20);
}

static void gunzip(const uint8_t *in, size_t n)
{
    struct gunzip_work *w = ROOM(struct gunzip_work);
    struct gunzip_stream *s = ROOM(struct gunzip_stream);
    struct zlib_stream *z = ROOM(struct zlib_stream);
    size_t out, all = 0;

    kosmos_gunzip(in, n, w, nowhere, &all, &out);
    kosmos_inflate(in, n, w, broken_room(5000), 5000, &out);
    kosmos_inflated_size(in, n, w, &out);
    kosmos_gunzip_begin(s);
    for (size_t at = 0; at < n; at += 511) {
        if (kosmos_gunzip_feed(s, in + at, n - at < 511 ? n - at : 511, nowhere, &all) != GUNZIP_WHOLE) break;
    }
    kosmos_gunzip_end(s);
    kosmos_zlib_begin(z);
    kosmos_zlib_feed(z, in, n, nowhere, &all);
}

static void mail(const uint8_t *in, size_t n)
{
    struct mime_msg *m = ROOM(struct mime_msg);
    struct mime_address *people = broken_room(8 * sizeof *people);
    char *value = broken_room(300);
    int ok;

    if (mime_parse(m, in, n) != 0) return;

    for (size_t p = 0; p < m->nparts && p < 20; p++) {
        size_t room = mime_part_bound(m, p);

        if (room > 0 && room <= (1u << 20)) {
            uint8_t *out = broken_malloc(room);
            size_t got = mime_part_bytes(m, p, out, room);

            broken_look(out, got);
            broken_free(out);
        }
        if (mime_header(m, p, "From", value, 300) >= 0) mime_addresses(value, people, 8);
        if (mime_header(m, p, "Subject", value, 300) >= 0) broken_look(value, strlen(value));
        if (mime_header(m, p, "Date", value, 300) >= 0) mime_date(value, &ok);
    }
    mime_preview(m, value, 300);
}

static void picture(const uint8_t *in, size_t n)
{
    static int (*const read[])(const uint8_t *, size_t, uint32_t **, unsigned *, unsigned *,
                               const char **) = {
        gfx_png_decode, gfx_jpeg_decode, gfx_gif_decode, gfx_webp_decode,
    };
    const char *kind = gfx_picture_kind(in, n), *why;
    uint32_t *pixels = NULL;
    unsigned w, h, which = 0;

    if (kind == NULL) return;
    if (strcmp(kind, "JPEG") == 0) which = 1;
    else if (strcmp(kind, "GIF") == 0) which = 2;
    else if (strcmp(kind, "WebP") == 0) which = 3;

    if (read[which](in, n, &pixels, &w, &h, &why) == GFX_PICTURE_OK) {
        broken_look(pixels, (size_t)w * h * 4);
        gfx_picture_free(pixels);
    }
}

static void exif(const uint8_t *in, size_t n)
{
    struct gfx_exif *e = ROOM(struct gfx_exif);
    uint8_t *copy = broken_room(n);
    const char *why;

    gfx_exif_read(in, n, e, &why);
    gfx_exif_read_tiff(in, n, 0, e, &why);
    gfx_exif_orientation(in, n);
    memcpy(copy, in, n);
    gfx_exif_for_copy(copy, n, 640, 480);
    memcpy(copy, in, n);
    gfx_exif_drop_place(copy, n);
}

static void svg(const uint8_t *in, size_t n)
{
    struct svg *s = NULL;
    struct svg_error err;

    if (svg_parse((const char *)in, n, &s, &err) != 0) return;

    struct svg_place place = { 0, 0, 64, 64, 0xff000000 };
    uint32_t *pixels = broken_room(64 * 64 * 4);

    svg_draw(s, pixels, 64, 64, 64, &place);
    svg_free(s);
}

static int xml_open(void *ud, const char *name, size_t len, const char *const *attrs,
                    const size_t *lens, size_t n)
{
    (void)ud;
    broken_look(name, len);
    for (size_t i = 0; i < n; i++) broken_look(attrs[i], lens[i]);
    return 0;
}

static int xml_text(void *ud, const char *text, size_t len)
{
    (void)ud;
    broken_look(text, len);
    return 0;
}

static void xml(const uint8_t *in, size_t n)
{
    static const struct xml_kit_ns ns[] = { { "a", 1, "http://www.w3.org/2005/Atom", 27 } };
    struct xml_kit_handler h = { NULL, xml_open, xml_text, xml_text };
    struct xml_kit_error err;

    xml_kit_parse((const char *)in, n, ns, 1, &h, &err);
}

static void glb(const uint8_t *in, size_t n)
{
    static const char *const names[] = { "wheel" };
    struct k3d_glb *g = ROOM(struct k3d_glb);
    const char *why;

    if (k3d_glb_read(in, n, names, 1, g, &why)) k3d_glb_free(g);
}

static void tile(const uint8_t *in, size_t n)
{
    struct mvt_tile *t = ROOM(struct mvt_tile);

    memset(t, 0, sizeof *t);
    mvt_decode(t, in, n);
    mvt_free(t);
}

static void tiles(const uint8_t *in, size_t n)
{
    struct pmtiles *a = ROOM(struct pmtiles);
    const uint8_t *bytes;
    size_t length;

    if (pmt_open(a, in, n, ROOM(struct gunzip_work)) != 0) return;

    for (unsigned z = 0; z < 15; z += 7) {
        if (pmt_find(a, z, (1u << z) / 3, (1u << z) / 2, &bytes, &length) == 0) broken_look(bytes, length);
    }
    pmt_close(a);
}

static void elf(const uint8_t *in, size_t n)
{
    static const struct elfimage_want want = { 62, 0x40000000, 4u << 20 };
    struct elfimage_plan *plan = ROOM(struct elfimage_plan);
    size_t length;

    elfimage_plan(in, n, n, &want, plan);
    if (elfimage_size(in, n, &want, &length) != NULL || length > (4u << 20)) return;
    elfimage_write(in, n, &want, broken_room(length), length, &length);
}

static void keyring(const uint8_t *in, size_t n)
{
    static const uint8_t key[KEYFILE_KEY_BYTES];
    uint8_t *file = broken_room(n);
    struct key_record *records = broken_room(4 * sizeof *records);
    size_t count;
    uint32_t next;

    memcpy(file, in, n);
    keyfile_place(file, n);
    keyfile_open(key, file, n, records, 4, &count, &next);
    lockfile_read(in, n, ROOM(struct lockfile));
    locktries_get(in, n, ROOM(struct locktries));
}

static void display(const uint8_t *in, size_t n)
{
    struct edid_info *e = ROOM(struct edid_info);

    /* As it came, and with each block's sum made right. */
    uint8_t *copy = broken_room(n);

    edid_decode(in, n, e);
    memcpy(copy, in, n);
    for (size_t at = 0; at + 128 <= n; at += 128) {
        uint8_t sum = 0;

        for (unsigned i = 0; i < 127; i++) sum = (uint8_t)(sum + copy[at + i]);
        copy[at + 127] = (uint8_t)(0u - sum);
    }
    if (edid_decode(copy, n, e) == 0) edid_preferred(e);
}

static void smbios(const uint8_t *in, size_t n)
{
    struct smbios_table t;

    smbios_entry(in, n, &t);
    smbios_system(in, n, ROOM(struct smbios_system));
}

#define READER(name) { #name, name }

const struct broken_reader broken_readers[] = {
    /* The longest first, so they do not end alone. */
    READER(kfs_disk), READER(tls_client), READER(tls_server), READER(pdf_font), READER(pdf_page),
    READER(net_stack),
    READER(picture), READER(hfsplus), READER(svg), READER(gunzip), READER(mail), READER(tiles),
    READER(usb_config), READER(usb_mouse), READER(usb_keys), READER(usb_mac), READER(usb_notify),
    READER(uvc_config), READER(uvc_payloads), READER(uac_config), READER(midi_config), READER(storage),
    READER(bluetooth), READER(hci_events), READER(wifi_frame), READER(station), READER(iwx_firmware),
    READER(dns), READER(probe), READER(smb_rpc), READER(http), READER(icy), READER(irc), READER(ftp),
    READER(ssh), READER(wireguard), READER(terminal), READER(zrle), READER(fat), READER(partitions),
    READER(exif), READER(xml), READER(glb), READER(tile), READER(elf), READER(keyring), READER(display),
    READER(smbios),
};

const unsigned broken_reader_count = LEN(broken_readers);
