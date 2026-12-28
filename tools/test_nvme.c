/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

/*
 * The NVMe driver (`hal/pc/nvme.c`) against a simulated controller: reading
 * and writing past the end of its rings, a command whose answer comes late,
 * one that never answers, and a drive with a write cache and without.
 */

#include <stdio.h>

#include "../hal/pc/nvme.c"

#define BASE     0x10000000u
#define SECTORS  4096u

enum { ANSWER, LATE, NEVER };

static uint32_t regs[0x40];
static uint8_t  media[SECTORS * 512u];
static uint8_t  cached[SECTORS * 512u];     /* what the drive's cache holds */
static bool     has_cache;
static int      mode;

static struct { unsigned sq_head, sq_tail, cq_tail; bool phase; } q[2];
static struct { bool waiting; struct sqe command; } late;
static unsigned sent, flushes;
static int checks, failures;

static void check(bool ok, const char *what)
{
    checks++;

    if (!ok) {
        failures++;
        printf("FAIL: %s\n", what);
    }
}

static void complete(unsigned n, const struct sqe *c)
{
    struct cqe *ring = n == 0 ? admin_cq : io_cq;
    struct cqe *e = &ring[q[n].cq_tail];

    e->dw[0] = 0;
    e->dw[3] = (c->dw[0] >> 16) | (q[n].phase ? 1u << 16 : 0u);
    q[n].cq_tail = (q[n].cq_tail + 1) % QUEUE_SLOTS;

    if (q[n].cq_tail == 0) {
        q[n].phase = !q[n].phase;
    }
}

static void perform(unsigned n, const struct sqe *c)
{
    uint8_t *data = (uint8_t *)(uintptr_t)(c->dw[6] | (uint64_t)c->dw[7] << 32);
    unsigned op = c->dw[0] & 0xffu;

    if (n == 0 && op == ADMIN_IDENTIFY && c->dw[10] == 0) {
        data[0] = SECTORS & 0xff;
        data[1] = SECTORS >> 8;
        data[130] = 9;
    } else if (n == 0 && op == ADMIN_IDENTIFY) {
        data[525] = has_cache ? 1 : 0;
    } else if (n == 1 && op == NVM_READ) {
        memcpy(data, cached + c->dw[10] * 512u, (c->dw[12] + 1u) * 512u);
    } else if (n == 1 && op == NVM_WRITE) {
        memcpy(cached + c->dw[10] * 512u, data, (c->dw[12] + 1u) * 512u);
    } else if (n == 1 && op == NVM_FLUSH) {
        memcpy(media, cached, sizeof media);
        flushes++;
    }

    complete(n, c);
}

uint32_t mmio_read32(uintptr_t at)
{
    at -= BASE;

    if (at == REG_CAP) {
        return 1023;                                /* queues of 1024 */
    }

    return at == REG_CSTS ? regs[REG_CC / 4] & CC_EN : at < sizeof regs ? regs[at / 4] : 0;
}

void mmio_write32(uintptr_t at, uint32_t value)
{
    at -= BASE;

    if (at < sizeof regs) {
        regs[at / 4] = value;
        return;
    }

    if (((at - 0x1000) / 4) % 2 != 0) {
        return;                                     /* a completion doorbell */
    }

    unsigned n = (unsigned)(at - 0x1000) / 8;

    for (q[n].sq_tail = value; q[n].sq_head != q[n].sq_tail;
         q[n].sq_head = (q[n].sq_head + 1) % QUEUE_SLOTS) {
        const struct sqe *c = n == 0 ? &admin_sq[q[n].sq_head] : &io_sq[q[n].sq_head];

        sent++;

        if (n == 1 && mode != ANSWER) {
            late.waiting = mode == LATE;
            late.command = *c;
            mode = ANSWER;
        } else {
            perform(n, c);
        }
    }
}

void pc_timer_wait_ms(unsigned ms)
{
    (void)ms;
}

bool pci_find_class(uint8_t base, uint8_t sub, unsigned index,
                    struct pci_device *out, unsigned *found)
{
    (void)base; (void)sub; (void)index; (void)found;
    memset(out, 0, sizeof *out);
    out->bar[0] = BASE;
    return true;
}

void pci_enable(struct pci_device *dev)
{
    (void)dev;
}

static bool start(bool cache)
{
    struct blkdev out;

    memset(q, 0, sizeof q);
    q[0].phase = q[1].phase = true;
    has_cache = cache;
    late.waiting = false;
    mode = ANSWER;
    return nvme_init(&out) && out.sectors == SECTORS;
}

int main(void)
{
    static uint8_t a[8192], b[8192], got[8192];
    bool same = true;

    memset(a, 0xa1, sizeof a);
    memset(b, 0xb2, sizeof b);

    check(start(true), "the drive did not start");

    for (unsigned i = 0; i < 100; i++) {
        memset(got, (int)i, sizeof got);
        same &= nvme_write(i * 16u, got, sizeof got);
    }

    for (unsigned i = 0; i < 100; i++) {
        same &= nvme_read(i * 16u, got, sizeof got) && got[0] == i && got[8191] == i;
    }

    check(same, "two hundred transfers round the rings came back wrong");

    /* A write in the cache reaches the disk with the flush. */
    check(nvme_write(0, a, 4096) && media[0] != 0xa1, "a write skipped the drive's cache");
    check(nvme_flush() && media[0] == 0xa1 && flushes == 1, "the flush did not reach the drive");

    /* The late answer: the read after it has to get its own bytes. */
    check(nvme_write(0, a, 4096) && nvme_write(8, b, 4096), "the two blocks were not written");
    mode = LATE;
    check(!nvme_read(0, got, 4096), "a command that did not answer was taken as done");

    unsigned before = sent;

    check(!nvme_read(8, got, 4096) && sent == before,
          "a command was sent while an earlier one could still answer");
    perform(1, &late.command);
    check(nvme_read(8, got, 4096) && memcmp(got, b, 4096) == 0,
          "after a late answer the read returned another command's bytes");
    check(nvme_read(0, got, 4096) && memcmp(got, a, 4096) == 0, "the drive did not go on");

    mode = NEVER;
    check(!nvme_flush() && !nvme_write(0, a, 512), "a dead drive was written to");

    check(start(false), "the drive without a cache did not start");
    before = sent;
    check(nvme_flush() && sent == before, "a drive without a cache was asked to flush");

    printf("%s: %d checks on the NVMe driver\n", failures ? "FAIL" : "PASS", checks);
    return failures != 0;
}
