/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The NTFS server**: an NTFS volume on a stick, read for `/Drives`
 * (`docs/drives.md`, *NTFS*; daily driver 8, piece 3; `ntfsproto.h`).
 *
 * The drive server owns `/Drives` and asks this process about a volume it
 * found NTFS's boot sector on. What is here is Kosmos's half - the messages,
 * the USB driver, which volumes are mounted - and what reads the filesystem
 * is `libntfs-3g`, through `kosmos_volume.c`, ported code's half. This file
 * includes neither the library nor the POSIX layer; the seam between them is
 * `kosmos_volume.h`, plain C.
 *
 * **In `ntfs.elf`, not in the system's image.** The role is a weak name in
 * `main.c` and this file is linked only into its own image, with the library
 * and the POSIX layer, which init starts from `/Home/System/NTFS` when it is
 * there (`init.lua`). A machine without it lists an NTFS volume as NTFS and
 * opens nothing, as it did before.
 *
 * **What it holds**: its own endpoint, the USB driver's *read* endpoint, and
 * the console's. Nothing else - a volume built to break the library breaks a
 * process that can read sticks.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "kosmos.h"
#include "blockproto.h"
#include "drivesproto.h"
#include "ntfsproto.h"
#include "init/say.h"
#include "../../runtime/ports/ntfs-3g/kosmos_volume.h"

#define SECTOR          512u
#define REGION_PAGES    (BLOCK_TRANSFER_MOST / 4096u)
#define REGION_SECTORS  (BLOCK_TRANSFER_MOST / SECTOR)

/* Volumes kept mounted at once. A fifth is mounted over the one asked about
 * least recently: a mount reads the MFT's first records, the upcase table
 * and $Bitmap, which is worth not doing on every request. */
#define MOUNTS_MOST     4u

static long blocks = -1;
static long console = -1;
static uint8_t *region;         /* where the driver's bytes arrive */
static uint32_t handle;         /* what BLOCK_OP_OPEN answered */

/* **The SATA driver's, for a volume on the computer's own disk** - a unit
 * with DRIVES_UNIT_DISK set (`drivesproto.h`, `docs/drives.md`, *Internal
 * disks*) - with a region and a handle of its own, as the drive server's. */
static long disks = -1;
static uint8_t *disk_region;
static uint32_t disk_handle;

struct mount {
    bool                 used;
    uint32_t             unit;
    uint64_t             first;
    uint64_t             sectors;
    unsigned long        asked;         /* a counter, for the least recent */
    struct kntfs_volume *v;
};

static struct mount mounts[MOUNTS_MOST];
static unsigned long asked_count;

static void say_line(const char *line)
{
    say(console, line);
}

/* `count` sectors of the volume from `lba`, which is the volume's own and
 * not the drive's, through the region and into `into`. */
static bool read_volume(void *ctx, uint64_t lba, uint32_t count, void *into)
{
    struct mount *m = ctx;
    struct message msg, rep;
    struct block_request *req = (struct block_request *)msg.data;
    struct block_reply out;

    if (region == NULL || count == 0u || count > REGION_SECTORS
        || lba >= m->sectors || count > m->sectors - lba) {
        return false;
    }

    const bool disk = (m->unit & DRIVES_UNIT_DISK) != 0u;

    if (disk && (disks < 0 || disk_region == NULL)) {
        return false;
    }

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(*req);
    req->op = BLOCK_OP_READ;
    req->unit = m->unit & ~DRIVES_UNIT_DISK;
    req->lba = m->first + lba;
    req->count = count;
    req->handle = disk ? disk_handle : handle;

    if (kosmos_call(disk ? disks : blocks, &msg, &rep) != 0 || rep.length < sizeof(out)) {
        return false;
    }

    memcpy(&out, rep.data, sizeof(out));

    if (out.error != BLOCK_OK) {
        return false;
    }

    memcpy(into, disk ? disk_region : region, (size_t)count * SECTOR);
    return true;
}

static uint32_t drives_error(enum kntfs_error e)
{
    switch (e) {
    case KNTFS_OK:         return DRIVES_OK;
    case KNTFS_NO_PATH:    return DRIVES_ERR_NO_PATH;
    case KNTFS_NOT_DIR:    return DRIVES_ERR_NOT_DIR;
    case KNTFS_DEVICE:     return DRIVES_ERR_DEVICE;
    case KNTFS_UNREADABLE: return DRIVES_ERR_UNREADABLE;
    case KNTFS_DAMAGED:    break;
    }
    return DRIVES_ERR_DAMAGED;
}

static void forget(struct mount *m)
{
    if (m->used) {
        kntfs_unmount(m->v);
    }

    memset(m, 0, sizeof(*m));
}

/* The volume a request names, mounted if it was not. */
static struct mount *mounted(const struct ntfs_request *r, uint32_t *why)
{
    struct mount *m = NULL;
    struct kntfs_source source;
    enum kntfs_error e;
    unsigned i;

    for (i = 0; i < MOUNTS_MOST; i++) {
        if (mounts[i].used && mounts[i].unit == r->unit && mounts[i].first == r->first
            && mounts[i].sectors == r->sectors) {
            mounts[i].asked = ++asked_count;
            return &mounts[i];
        }
    }

    for (i = 0; i < MOUNTS_MOST; i++) {
        if (!mounts[i].used) {
            m = &mounts[i];
            break;
        }

        if (m == NULL || mounts[i].asked < m->asked) {
            m = &mounts[i];
        }
    }

    forget(m);
    m->unit = r->unit;
    m->first = r->first;
    m->sectors = r->sectors;

    memset(&source, 0, sizeof(source));
    source.read = read_volume;
    source.ctx = m;
    source.sectors = r->sectors;
    source.most = REGION_SECTORS;

    m->v = kntfs_mount(&source, &e);

    if (m->v == NULL) {
        *why = drives_error(e);
        memset(m, 0, sizeof(*m));
        return NULL;
    }

    m->used = true;
    m->asked = ++asked_count;
    return m;
}

static void reply_with(uint64_t to, const struct drives_reply *rep)
{
    struct message out;

    memset(&out, 0, sizeof(out));
    out.length = sizeof(*rep);
    memcpy(out.data, rep, sizeof(*rep));
    (void)kosmos_reply(to, &out);
}

static void fail(uint64_t to, uint32_t code)
{
    struct drives_reply rep;

    memset(&rep, 0, sizeof(rep));
    rep.error = code;
    reply_with(to, &rep);
}

static void answer_read(uint64_t sender, struct mount *m, const struct drives_request *req,
                        long cap)
{
    struct drives_reply rep;
    bool into = (req->flags & DRIVES_REGION) != 0u;
    long pages = 0, mapped = -1;
    uint8_t *to;
    uint64_t room;
    uint32_t got = 0;
    uint64_t size = 0;
    enum kntfs_error e;

    memset(&rep, 0, sizeof(rep));

    if (into) {
        if (cap < 0 || (pages = kosmos_mem_size(cap)) <= 0
            || (mapped = kosmos_mem_map(cap)) < 0) {
            fail(sender, DRIVES_ERR_REGION);
            return;
        }

        to = (uint8_t *)(uintptr_t)mapped;
        room = (uint64_t)pages * 4096u;
    } else {
        to = (uint8_t *)rep.u.data;
        room = DRIVES_DATA_MAX;
    }

    if (room > req->length) {
        room = req->length;
    }

    e = kntfs_read(m->v, req->path, req->at, to, (uint32_t)room, &got, &size);

    if (into) {
        kosmos_share_unmap((unsigned long)mapped, (unsigned long)pages);
    }

    if (e != KNTFS_OK) {
        fail(sender, drives_error(e));
        return;
    }

    rep.size = size;
    rep.length = got;
    rep.more = (req->at + got < size) ? 1u : 0u;
    reply_with(sender, &rep);
}

static void answer(const struct message *msg, uint64_t sender, long cap)
{
    struct ntfs_request r;
    struct drives_reply rep;
    struct mount *m;
    uint32_t why = DRIVES_ERR_DAMAGED;

    if (msg->length < sizeof(r)) {
        fail(sender, DRIVES_ERR_BAD_OP);
        return;
    }

    memcpy(&r, msg->data, sizeof(r));
    r.req.path[DRIVES_PATH_MAX - 1u] = '\0';

    m = mounted(&r, &why);

    if (m == NULL) {
        fail(sender, why);
        return;
    }

    memset(&rep, 0, sizeof(rep));

    switch (r.req.op) {
    case NTFS_OP_FACTS: {
        struct kntfs_facts facts;
        struct ntfs_facts out;

        kntfs_facts(m->v, &facts);
        memset(&out, 0, sizeof(out));
        memcpy(out.label, facts.label, sizeof(out.label));
        out.label[sizeof(out.label) - 1u] = '\0';
        out.bytes = facts.bytes;
        out.free_bytes = facts.free_bytes;
        memcpy(rep.u.data, &out, sizeof(out));
        rep.length = sizeof(out);
        reply_with(sender, &rep);
        return;
    }

    case DRIVES_OP_GETATTR: {
        bool directory = false;
        enum kntfs_error e = kntfs_stat(m->v, r.req.path, &rep.size, &directory);

        if (e != KNTFS_OK) {
            fail(sender, drives_error(e));
            return;
        }

        rep.directory = directory ? 1u : 0u;
        reply_with(sender, &rep);
        return;
    }

    case DRIVES_OP_LIST: {
        struct kntfs_entry page[DRIVES_ENTRIES_MAX];
        uint32_t count = 0, i;
        bool more = false;
        enum kntfs_error e = kntfs_list(m->v, r.req.path, r.req.offset, page,
                                        DRIVES_ENTRIES_MAX, &count, &more);

        if (e != KNTFS_OK) {
            fail(sender, drives_error(e));
            return;
        }

        for (i = 0; i < count; i++) {
            _Static_assert(sizeof(page[0].name) == sizeof(rep.u.entries[0].name),
                           "an NTFS name and a /Drives name are one size");
            memcpy(rep.u.entries[i].name, page[i].name, sizeof(page[i].name));
            rep.u.entries[i].size = page[i].directory ? 0u : page[i].size;
            rep.u.entries[i].directory = page[i].directory ? 1u : 0u;
        }

        rep.directory = 1u;
        rep.count = count;
        rep.more = more ? 1u : 0u;
        reply_with(sender, &rep);
        return;
    }

    case DRIVES_OP_READ:
        answer_read(sender, m, &r.req, cap);
        return;
    }

    fail(sender, DRIVES_ERR_BAD_OP);
}

void ntfs_server(long endpoint, long blocks_cap, long console_cap, long disks_cap)
{
    long region_cap, at;

    blocks = blocks_cap;
    disks = disks_cap;
    console = console_cap;
    kntfs_say_with(say_line);

    /* The region the driver copies sectors into, made once, as the drive
     * server's is - and handed to the driver with BLOCK_OP_OPEN. */
    region_cap = kosmos_mem_create(REGION_PAGES);

    if (region_cap < 0 || (at = kosmos_mem_map(region_cap)) < 0) {
        say(console, "ntfs: no memory for its buffer\n");
        return;
    }

    region = (uint8_t *)(uintptr_t)at;

    {
        struct message msg, rep;
        struct block_request *req = (struct block_request *)msg.data;
        struct block_reply out;

        memset(&msg, 0, sizeof(msg));
        msg.length = sizeof(*req);
        msg.cap_plus_one = (uint32_t)(region_cap + 1);
        req->op = BLOCK_OP_OPEN;

        if (kosmos_call(blocks, &msg, &rep) != 0 || rep.length < sizeof(out)
            || (memcpy(&out, rep.data, sizeof(out)), out.error != BLOCK_OK)) {
            say(console, "ntfs: the USB driver would not take its buffer\n");
            return;
        }

        handle = out.handle;
    }

    /* And the SATA driver's region, the same way; refused, and only the
     * sticks' NTFS volumes open. */
    if (disks >= 0) {
        struct message msg, rep;
        struct block_request *req = (struct block_request *)msg.data;
        struct block_reply out;
        long disk_cap = kosmos_mem_create(REGION_PAGES);
        long disk_at = disk_cap < 0 ? -1 : kosmos_mem_map(disk_cap);

        memset(&msg, 0, sizeof(msg));
        msg.length = sizeof(*req);
        msg.cap_plus_one = (uint32_t)(disk_cap + 1);
        req->op = BLOCK_OP_OPEN;

        if (disk_at < 0 || kosmos_call(disks, &msg, &rep) != 0 || rep.length < sizeof(out)
            || (memcpy(&out, rep.data, sizeof(out)), out.error != BLOCK_OK)) {
            say(console, "ntfs: the SATA driver would not take its buffer; "
                         "only sticks are read\n");
            disks = -1;
        } else {
            disk_region = (uint8_t *)(uintptr_t)disk_at;
            disk_handle = out.handle;
        }
    }

    say(console, "ntfs: serving the drive server\n");

    for (;;) {
        struct message msg;
        uint64_t sender = 0;
        long cap;

        if (kosmos_receive(endpoint, &msg, &sender, 0, 0) != 0) {
            return;
        }

        cap = msg.cap_plus_one ? (long)msg.cap_plus_one - 1 : -1;
        answer(&msg, sender, cap);

        if (cap >= 0) {
            (void)kosmos_cap_drop(cap);
        }
    }
}
