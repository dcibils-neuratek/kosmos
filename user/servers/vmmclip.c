/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A sandbox's clipboard line: virtio-console (`vmmclip.h`), VIRTIO 1.2
 * §5.3 with one port and no features. Queue 0 carries bytes to the guest
 * and queue 1 from it.
 *
 * The guest's driver spins until each write is taken, so a write is always
 * taken: what finds the ring full is dropped. The window asks for the
 * guest's text a piece at a time, and a piece fits the ring.
 */

#include <stddef.h>
#include <string.h>

#include "vdev.h"
#include "vmmclip.h"
#include "vmmscreen.h"

#define VIRTIO_ID_CONSOLE   3u
#define TO_GUEST            0u
#define FROM_GUEST          1u

static struct vdev dev;
static struct vmm_clip_ring *in, *out;
static uint32_t given;                  /* bytes of `in`'s next item already given */
static bool on;

/* The port has no size: every byte of its configuration is 0. */
static void config(struct vdev *d, uint64_t off, uint8_t *to, unsigned size)
{
    (void)d;
    (void)off;
    memset(to, 0, size);
}

/* Adds `n` bytes to the window's ring, in items, while there is room. */
static void keep(const uint8_t *from, uint32_t n)
{
    uint32_t head = out->head;
    uint32_t tail = __atomic_load_n(&out->tail, __ATOMIC_ACQUIRE);

    while (n > 0 && head - tail < VMM_CLIP_ITEMS) {
        struct vmm_clip_item *item = &out->item[head % VMM_CLIP_ITEMS];
        uint32_t want = n < VMM_CLIP_BYTES ? n : VMM_CLIP_BYTES;

        memcpy(item->data, from, want);
        item->length = want;
        from += want;
        n -= want;
        head++;
    }

    __atomic_store_n(&out->head, head, __ATOMIC_RELEASE);
}

static void notify(struct vdev *d, unsigned q)
{
    struct vdev_chain c;

    if (q == FROM_GUEST) {
        while (vdev_pop(d, q, &c)) {
            for (unsigned i = 0; i < c.nin; i++) {
                keep(c.in[i], c.in_len[i]);
            }

            vdev_push(d, q, c.head, 0);
        }
    }

    vmmclip_pump();
}

bool vmmclip_start(void *page, uint64_t bytes)
{
    const struct vmm_screen *screen = (const struct vmm_screen *)page;
    uint64_t at = screen->clip;

    if (at < VMM_SCREEN_HEAD || at % 4096 != 0 || at + 2 * sizeof(struct vmm_clip_ring) > bytes) {
        return false;
    }

    in = (struct vmm_clip_ring *)((uint8_t *)page + at);
    out = in + 1;
    dev.id = VIRTIO_ID_CONSOLE;
    dev.queues = 2;
    dev.config = config;
    dev.notify = notify;

    /* The rings' shape, for `sys.ring_push` and `sys.ring_take`. */
    in->count = out->count = VMM_CLIP_ITEMS;
    in->bytes = out->bytes = sizeof(struct vmm_clip_item);
    on = true;
    return true;
}

void vmmclip_pump(void)
{
    uint32_t tail, head;

    if (!on) {
        return;
    }

    tail = in->tail;
    head = __atomic_load_n(&in->head, __ATOMIC_ACQUIRE);

    if (head - tail > VMM_CLIP_ITEMS) {
        tail = head;                    /* not a count of items: none of it read */
    }

    while (tail != head) {
        const struct vmm_clip_item *item = &in->item[tail % VMM_CLIP_ITEMS];
        uint32_t length = item->length;
        struct vdev_chain c;
        uint32_t put;

        if (length > VMM_CLIP_BYTES || given >= length) {
            given = 0;
            tail++;
            continue;
        }

        if (!vdev_pop(&dev, TO_GUEST, &c)) {
            break;                      /* the guest has no buffer yet */
        }

        put = vdev_scatter(&c, item->data + given, length - given);
        vdev_push(&dev, TO_GUEST, c.head, put);
        given += put;
    }

    __atomic_store_n(&in->tail, tail, __ATOMIC_RELEASE);
}

bool vmmclip_on(void)
{
    return on;
}

bool vmmclip_mmio(uint64_t off, unsigned size, bool write, uint64_t *value)
{
    return on && vdev_mmio(&dev, off, size, write, value);
}

bool vmmclip_raised(void)
{
    return on && vdev_raised(&dev);
}
