/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Low Energy keyboards and mice on the host (`bluetooth.md` B6): `le.c`,
 * with `smp.c` and `hogp.c` under it, walked against `btsim`'s LE mouse
 * as `bluetooth.c` drives it - every command one at a time, every ACL
 * packet within the controller's buffers.
 *
 * Pairing by Just Works and by Passkey Entry, a wrong passkey, a device
 * that comes back by itself through the filter accept list, a key handed
 * back after a restart and one the device no longer holds, a connection
 * given up on, and LE sharing Classic's buffers. The movement is the LE
 * mouse's: 300 right, 200 up and a notch of the wheel, then its left
 * button down and up.
 */

#include <stdio.h>
#include <string.h>

#include "../user/drivers/bluetooth/le.h"
#include "../user/drivers/bluetooth/btsim.h"
#include "../user/include/hciring.h"

static int checks;
static int fails;

static void check(int ok, const char *what)
{
    if (ok) {
        checks++;
    } else {
        fails++;
        printf("  not ok: %s\n", what);
    }
}

static const uint8_t SEED[32] = { 1, 2, 3, 4, 5, 6, 7, 8, 9 };

struct host {
    struct btsim *sim;
    struct classic c;
    struct le l;
    struct classic_command queue[64];
    unsigned head, count;
    bool outstanding;
    uint16_t sent;
    uint32_t news;
    uint8_t key_type;
    int32_t dx, dy, wheel;
    unsigned moves, presses, releases;
    uint32_t last_buttons;
};

static void send_command(struct btsim *s, uint16_t opcode, const uint8_t *p,
                         unsigned n)
{
    uint8_t packet[4 + 255];

    packet[0] = HCI_PACKET_COMMAND;
    packet[1] = (uint8_t)opcode;
    packet[2] = (uint8_t)(opcode >> 8);
    packet[3] = (uint8_t)n;
    memcpy(packet + 4, p, n);
    btsim_take(s, packet, 4u + n);
}

static void apply(struct host *h, const struct classic_out *out)
{
    unsigned i;

    for (i = 0; i < out->commands; i++) {
        h->queue[(h->head + h->count++) % 64] = out->cmd[i];
    }
    h->news |= out->news;
    if (out->news & CLASSIC_NEWS_PAIRED) {
        h->key_type = out->key_type;
    }
    if (out->moved) {
        uint32_t b = le_buttons(&h->l);

        h->moves++;
        h->dx += out->dx;
        h->dy += out->dy;
        h->wheel += out->wheel;
        h->presses += (b & 1u) && !(h->last_buttons & 1u);
        h->releases += !(b & 1u) && (h->last_buttons & 1u);
        h->last_buttons = b;
    }
}

static void run(struct host *h)
{
    uint8_t packet[BTSIM_PACKET_MAX], acl[HCI_RING_SLOT];
    unsigned rounds;

    for (rounds = 0; rounds < 5000; rounds++) {
        struct classic_out out;
        unsigned n;
        bool any = false;

        if (!h->outstanding && h->count != 0) {
            struct classic_command *k = &h->queue[h->head];

            h->head = (h->head + 1u) % 64;
            h->count--;
            h->outstanding = true;
            h->sent = k->opcode;
            send_command(h->sim, k->opcode, k->params, k->length);
            any = true;
        }
        while ((n = le_next_acl(&h->l, acl + 1, sizeof acl - 1)) != 0) {
            acl[0] = HCI_PACKET_ACL;
            btsim_take(h->sim, acl, n + 1u);
            any = true;
        }
        if ((n = btsim_next(h->sim, packet, sizeof packet)) != 0) {
            struct hci_event e;
            struct hci_answer a;

            any = true;
            classic_out_clear(&out);
            if (packet[0] == HCI_PACKET_ACL) {
                if (!le_acl(&h->l, packet + 1, n - 1, &out)) {
                    classic_acl(&h->c, packet + 1, n - 1, &out);
                }
            } else if (hci_decode_event(packet + 1, n - 1, &e)) {
                if (hci_decode_answer(&e, &a)) {
                    if (h->outstanding && a.opcode == h->sent) {
                        h->outstanding = false;
                        if (!le_answered(&h->l, &a, &out)) {
                            classic_answered(&h->c, &a, &out);
                        }
                    }
                } else if (!le_event(&h->l, &e, &out)) {
                    classic_event(&h->c, &e, &out);
                }
            }
            apply(h, &out);
        }
        if (!any) {
            return;
        }
    }
}

/* Reset, the stack's event mask, and LE's buffers asked for: LE started
 * with what LE Read Buffer Size said, which is none - Classic's pool -
 * when the controller is made to share. */
static void host_start(struct host *h, struct btsim *s, bool shared)
{
    static const uint8_t mask[8] = { 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x5F, 0x3F, 0x2C };
    static const uint8_t own[6] = { 0x4F, 0x4D, 0x53, 0x4F, 0x4B, 0x02 };
    uint8_t p[BTSIM_PACKET_MAX];
    struct le_key keys[LE_KEYS_KEPT];

    memcpy(keys, h->l.keys, sizeof keys);
    memset(h, 0, sizeof *h);
    memcpy(h->l.keys, keys, sizeof keys);
    h->sim = s;
    uint16_t length = 0;
    uint8_t packets = 0;

    send_command(s, HCI_RESET, 0, 0);
    send_command(s, 0x0C01, mask, 8);
    s->le_shared = shared;
    send_command(s, HCI_LE_READ_BUFFER_SIZE, 0, 0);
    while (btsim_next(s, p, sizeof p)) {
        if (p[1] == 0x0E && p[4] == 0x02 && p[5] == 0x20 && p[6] == 0) {
            length = (uint16_t)(p[7] | p[8] << 8);
            packets = p[9];
        }
    }
    classic_start(&h->c, BTSIM_ACL_LENGTH, BTSIM_ACL_PACKETS);
    le_start(&h->l, own, length, packets, &h->c, SEED);
}

static void pair(struct host *h)
{
    struct classic_out out;

    classic_out_clear(&out);
    check(le_pair(&h->l, btsim_le_address, 1, &out), "pair: begun");
    apply(h, &out);
    run(h);
}

static bool moved_once(const struct host *h)
{
    return h->dx == BTSIM_MOUSE_DX && h->dy == BTSIM_MOUSE_DY && h->wheel == 1
        && h->presses == 1 && h->releases == 1 && h->last_buttons == 0;
}

static struct btsim sim;
static struct host host;

static void test_just_works(void)
{
    const struct le_key *k;
    const struct le_link *link;

    btsim_start(&sim);
    host_start(&host, &sim, false);
    pair(&host);

    check(host.l.pair.state == CLASSIC_PAIR_DONE, "just works: paired");
    check(host.key_type == (LE_KEY_MARK | LE_KEY_RANDOM),
          "just works: an LE key, random address, not authenticated");
    k = le_key_for(&host.l, btsim_le_address);
    check(k != 0 && sim.le.paired && memcmp(k->ltk, sim.le.ltk, 16) == 0,
          "just works: both sides made the same LTK");
    check(sim.le.encrypted && sim.le.encryptions == 1, "just works: encrypted with it");
    check(host.l.free == &host.l.own_free && host.l.acl_length == BTSIM_LE_ACL_LENGTH,
          "just works: LE's own buffers, 27 bytes");
    link = le_link_to(&host.l, btsim_le_address);
    check(link != 0 && link->hid_up && link->hogp.reports == 1
          && link->hogp.report[0].id == 0 && link->hogp.map_length == 64,
          "just works: one input report found, and the 64-byte Report Map read in pieces");
    check(link != 0 && link->hid.layout.report && link->hid.layout.mouse.ok,
          "just works: the Report Map read as a mouse");
    check(sim.le.cccd == 1 && sim.le.notifications == 3, "just works: notifications on");
    check(moved_once(&host), "just works: 300 right, 200 up, a notch, a click");
    check(sim.le.update_answered && sim.le.update_result == 1,
          "just works: its parameter update refused");
    check((host.news & CLASSIC_NEWS_KEYBOARD) != 0, "just works: its input said on");
    check(*host.l.free == BTSIM_LE_ACL_PACKETS && host.l.tx_count == 0,
          "just works: every buffer given back");
}

static void test_passkey(bool wrong)
{
    btsim_start(&sim);
    sim.le.io = SMP_IO_KEYBOARD_ONLY;
    host_start(&host, &sim, false);
    pair(&host);

    check(host.l.pair.state == CLASSIC_PAIR_PASSKEY && host.l.pair.passkey < 1000000u,
          "passkey: six digits to show");
    btsim_le_type(&sim, wrong ? (host.l.pair.passkey + 1u) % 1000000u
                              : host.l.pair.passkey);
    run(&host);

    if (wrong) {
        check(host.l.pair.state == CLASSIC_PAIR_FAILED
              && host.l.pair.why == CLASSIC_WHY_PASSKEY
              && host.l.pair.status == SMP_FAIL_CONFIRM,
              "wrong passkey: failed, the passkey");
        check(le_key_for(&host.l, btsim_le_address) == 0 && !sim.le.paired,
              "wrong passkey: no key on either side");
        check(le_link_to(&host.l, btsim_le_address) == 0, "wrong passkey: let go");
        return;
    }
    check(host.l.pair.typed == 6, "passkey: six keypresses seen");
    check(host.l.pair.state == CLASSIC_PAIR_DONE, "passkey: paired");
    check(host.key_type == (LE_KEY_MARK | LE_KEY_RANDOM | LE_KEY_AUTHENTICATED),
          "passkey: the key is authenticated");
    check(moved_once(&host), "passkey: it moves");
}

static void test_comes_back(void)
{
    struct classic_out out;

    btsim_start(&sim);
    host_start(&host, &sim, false);
    pair(&host);

    classic_out_clear(&out);
    check(le_disconnect(&host.l, btsim_le_address, &out), "back: let go");
    apply(&host, &out);
    run(&host);
    check(!sim.le.connected && sim.le.asleep, "back: it sleeps");
    check(sim.initiating && sim.initiating_list && sim.accepted == 1
          && host.l.connecting == LE_BACKGROUND,
          "back: a connection waits for it on the accept list");

    host.dx = host.dy = host.wheel = 0;
    host.presses = host.releases = 0;
    check(btsim_le_wake(&sim), "back: it wakes");
    run(&host);
    check(sim.le.encrypted && sim.le.encryptions == 2, "back: encrypted with the kept LTK");
    check(host.l.pair.state == CLASSIC_PAIR_DONE, "back: no pairing");
    check(moved_once(&host), "back: it moves again");
}

static void test_restart(void)
{
    struct le_key kept;
    struct classic_out out;

    /* Paired, then the stack starts again and the keyring hands the key
     * back; the controller's reset wakes the mouse. */
    btsim_start(&sim);
    host_start(&host, &sim, false);
    pair(&host);
    kept = *le_key_for(&host.l, btsim_le_address);
    memset(&host.l, 0, sizeof host.l);
    host_start(&host, &sim, false);

    classic_out_clear(&out);
    check(le_key_add(&host.l, kept.address, kept.ltk, kept.type, &out),
          "restart: the keyring's key handed back");
    check(!le_key_add(&host.l, kept.address, kept.ltk, 0x05, &out),
          "restart: a Classic type is not LE's");
    apply(&host, &out);
    run(&host);
    check(sim.le.encrypted && moved_once(&host), "restart: it came back and moves");

    /* A key the device no longer holds: encryption refused, let go. */
    kept.ltk[0] ^= 1;
    memset(&host.l, 0, sizeof host.l);
    host_start(&host, &sim, false);
    classic_out_clear(&out);
    check(le_key_add(&host.l, kept.address, kept.ltk, kept.type, &out),
          "wrong key: handed back");
    apply(&host, &out);
    run(&host);
    check(sim.le.refused_ltks == 1 && !sim.le.encrypted,
          "wrong key: the device refused it");
    check((host.news & CLASSIC_NEWS_DISCONNECTED) != 0 && host.moves == 0,
          "wrong key: let go, nothing read");
}

static void test_give_up(void)
{
    struct classic_out out;

    btsim_start(&sim);
    host_start(&host, &sim, false);
    sim.le.asleep = true;
    pair(&host);
    check(host.l.pair.state == CLASSIC_PAIR_CONNECTING && sim.initiating,
          "give up: still connecting");
    classic_out_clear(&out);
    le_give_up(&host.l, &out);
    apply(&host, &out);
    run(&host);
    check(host.l.pair.state == CLASSIC_PAIR_FAILED
          && host.l.pair.why == CLASSIC_WHY_NO_ANSWER && !sim.initiating,
          "give up: cancelled, no answer");
}

static void test_pair_past_the_list(void)
{
    static const uint8_t other[6] = { 1, 2, 3, 4, 5, 0xC6 };
    static const uint8_t ltk[16] = { 9 };
    struct classic_out out;

    /* Another kept device waits on the list: pairing cancels that wait,
     * connects directly, then waits for the other again. */
    btsim_start(&sim);
    host_start(&host, &sim, false);
    classic_out_clear(&out);
    check(le_key_add(&host.l, other, ltk, LE_KEY_MARK | LE_KEY_RANDOM, &out),
          "past the list: another device kept");
    apply(&host, &out);
    run(&host);
    check(host.l.connecting == LE_BACKGROUND, "past the list: waiting for it");
    pair(&host);
    check(host.l.pair.state == CLASSIC_PAIR_DONE && moved_once(&host),
          "past the list: the mouse paired and moves");
    check(host.l.connecting == LE_BACKGROUND && sim.accepted == 1
          && memcmp(sim.accept[0] + 1, other, 6) == 0,
          "past the list: waiting for the other again");
}

static void test_shared(void)
{
    btsim_start(&sim);
    host_start(&host, &sim, true);
    pair(&host);
    check(host.l.free == &host.c.acl_free && host.l.acl_length == BTSIM_ACL_LENGTH,
          "shared: LE on Classic's pool");
    check(host.l.pair.state == CLASSIC_PAIR_DONE && moved_once(&host),
          "shared: paired and moving");
    check(host.c.acl_free == BTSIM_ACL_PACKETS, "shared: every buffer given back");
}

static void test_att_refused(void)
{
    static const uint8_t mtu[3] = { ATT_MTU_REQUEST, 0x00, 0x02 };
    static const uint8_t group[7] = { ATT_GROUP_REQUEST, 1, 0, 0xFF, 0xFF, 0x00, 0x28 };
    static const uint8_t command[5] = { 0x52, 3, 0, 1, 0 };
    static const uint8_t indication[4] = { ATT_INDICATION, 3, 0, 1 };
    uint8_t out[ATT_MTU];

    check(att_refuse(mtu, 3, out) == 3 && out[0] == ATT_MTU_RESPONSE && out[1] == 23,
          "att: an MTU request answered with 23");
    check(att_refuse(group, 7, out) == 5 && out[0] == ATT_ERROR && out[1] == ATT_GROUP_REQUEST
          && out[4] == ATT_ERROR_NOT_FOUND, "att: no services here");
    check(att_refuse(command, 5, out) == 0, "att: a command is not answered");
    check(att_refuse(indication, 4, out) == 1 && out[0] == ATT_CONFIRMATION,
          "att: an indication confirmed");
}

int main(void)
{
    test_just_works();
    test_passkey(false);
    test_passkey(true);
    test_comes_back();
    test_restart();
    test_give_up();
    test_pair_past_the_list();
    test_shared();
    test_att_refused();
    printf("btle: %d checks, %d failed\n", checks, fails);
    return fails != 0;
}
