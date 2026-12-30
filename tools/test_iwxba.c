/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/* The host test of 802.11n's bundles (`user/drivers/net/iwx_ba.c`): the
 * agreement's frames, and frames given out in order. */
#include <stdio.h>
#include <string.h>

#include "../user/drivers/net/iwx_ba.h"

static unsigned checks, failures;
static uint16_t given[256];
static unsigned count;
static uint8_t bytes[IWX_BA_WINDOW][IWX_BA_FRAME_MAX];
static struct iwx_ba ba;

static void check(bool ok, const char *what)
{
    checks++;
    if (!ok) {
        failures++;
        printf("  - %s\n", what);
    }
}

/* Each frame carries its own number, so a slot reused too early shows. */
static void give(const struct iwx_mpdu *m)
{
    given[count++] = (uint16_t)(m->frame[0] | m->frame[1] << 8);
}

static void hear(unsigned number, unsigned next, uint32_t status, bool old)
{
    uint8_t frame[64] = { (uint8_t)number, (uint8_t)(number >> 8) };
    struct iwx_mpdu m = { .frame = frame, .length = sizeof(frame), .status = status };

    m.reorder = (uint32_t)(next & 0xfffu) | (uint32_t)(number & 0xfffu) << 12 |
                (old ? 1u << 31 : 0u);
    iwx_ba_frame(&ba, &m, give);
}

static void start(uint16_t first)
{
    struct iwx_ba_request r = { .dialog = 1, .tid = 0, .window = 64, .first = first };

    count = 0;
    iwx_ba_start(&ba, 3, &r, bytes);
}

static bool in_order(unsigned first, unsigned n)
{
    unsigned i;

    if (count != n) return false;
    for (i = 0; i < n; i++) {
        if (given[i] != ((first + i) & 0xfffu)) return false;
    }
    return true;
}

static void test_order(void)
{
    unsigned i;

    start(100);
    for (i = 100; i < 105; i++) hear(i, i + 1, 0, false);
    check(in_order(100, 5) && ba.held == 0, "frames in order are given at once");

    start(100);
    hear(100, 101, 0, false);
    hear(102, 101, 0, false);
    hear(103, 101, 0, false);
    check(count == 1 && ba.held == 2, "frames after a missing one are held");
    hear(101, 104, 0, false);
    check(in_order(100, 4) && ba.held == 0, "the missing one lets them all go, in order");

    start(4094);
    hear(4094, 4095, 0, false);
    hear(0, 4095, 0, false);
    hear(1, 4095, 0, false);
    hear(4095, 2, 0, false);
    check(in_order(4094, 4), "numbers go round at 4096");

    start(10);
    hear(10, 11, 0, false);
    hear(12, 11, 0, false);
    iwx_ba_release(&ba, 13, give);
    check(count == 2 && given[1] == 12 && ba.head == 13, "a frame given up on does not hold the rest");
    hear(11, 13, 0, true);
    check(count == 2, "one older than the window is dropped");
    hear(13, 14, 1u << 22, false);
    check(count == 2, "one that came twice is dropped");
    hear(13, 14, 0, false);
    check(count == 3, "and the next one is given");

    start(200);
    hear(150, 150, 0, true);
    check(count == 1, "one sent before the agreement is given");

    /* A window's worth held behind one missing frame. */
    start(0);
    for (i = 1; i < 64; i++) hear(i, 0, 0, false);
    check(count == 0 && ba.held == 63, "63 frames wait for the first");
    hear(0, 64, 0, false);
    check(in_order(0, 64), "and all 64 are given in order");
}

static void test_agreement(void)
{
    static const uint8_t mac[6] = { 2, 0, 0, 0, 0, 1 }, bssid[6] = { 2, 0, 0, 0, 0, 2 };
    uint8_t ask[33] = { 0xd0, 0 }, answer[IWX_BA_ANSWER_BYTES], tid = 9;
    struct iwx_ba_request r;

    memcpy(ask + 4, mac, 6);
    memcpy(ask + 10, bssid, 6);
    ask[24] = 3;                                /* block ack, a request */
    ask[26] = 7;                                /* its dialog */
    ask[27] = 0x02 | 5 << 2 | 1;                /* immediate, TID 5, A-MSDU, window 64 */
    ask[28] = 64 >> 2;
    ask[31] = 0x30;                             /* from 0x123 */
    ask[32] = 0x12;
    check(iwx_ba_request_read(ask, sizeof(ask), &r) && r.dialog == 7 && r.tid == 5 &&
          r.window == 64 && r.first == 0x123, "a request is read");
    check(!iwx_ba_request_read(ask, sizeof(ask) - 1, &r), "a short one is refused");
    ask[27] &= (uint8_t)~0x02;
    check(!iwx_ba_request_read(ask, sizeof(ask), &r), "a delayed agreement is refused");
    ask[27] = 0x02 | 9 << 2;
    check(!iwx_ba_request_read(ask, sizeof(ask), &r), "and a TID above 7");
    ask[27] = 0x02 | 5 << 2;
    ask[28] = 0;
    check(iwx_ba_request_read(ask, sizeof(ask), &r) && r.window == 64,
          "no window asked for is the whole one");

    iwx_ba_answer(&r, true, mac, bssid, 5, answer);
    check(answer[0] == 0xd0 && memcmp(answer + 4, bssid, 6) == 0 && memcmp(answer + 10, mac, 6) == 0 &&
          answer[24] == 3 && answer[25] == 1 && answer[26] == 7 && answer[27] == 0 &&
          answer[29] == (0x02 | 5 << 2) && answer[30] == 64 >> 2,
          "the answer names the dialog, the TID and the window, without A-MSDUs");
    iwx_ba_answer(&r, false, mac, bssid, 6, answer);
    check(answer[27] == 37, "a refusal says declined");

    ask[25] = 2;                                /* DELBA from the sender, TID 5 */
    ask[26] = 0;
    ask[27] = 0x08 | 5 << 4;
    check(iwx_ba_ended(ask, sizeof(ask), &tid) && tid == 5, "an ended agreement is read");
    ask[27] = 5 << 4;
    check(!iwx_ba_ended(ask, sizeof(ask), &tid), "one about frames this side sends is not ours");
}

int main(void)
{
    test_order();
    test_agreement();
    printf("%s: %u checks on 802.11n's bundles, %u failed\n", failures ? "FAIL" : "PASS",
           checks, failures);
    return failures != 0;
}
