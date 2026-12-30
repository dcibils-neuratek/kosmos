/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Serves `/Devices/update`: puts a new Kosmos in the stick's spare place, and
 * records it as good once it reaches the desktop (`docs/selfupdate.md`).
 *
 * It takes only a Kosmos signed with the packages' key. The bytes are copied
 * into its own memory before they are checked, so a caller cannot change them
 * between the check and the write. One worker at a time does the work, and
 * this loop goes on answering.
 */
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "blockproto.h"
#include "bootplace.h"
#include "kosmos.h"
#include "packageskey.h"
#include "updateproto.h"
#include "updatesign.h"
#include "init/say.h"

void updated_server(long endpoint, long blocks_door, long write_door, long console_cap);

#if defined(__x86_64__)
#define ARCH "x86_64"
#else
#define ARCH "aarch64"
#endif

/* The one program that says the desktop is up. The runner says which file a
 * process runs before its first line, and nothing can change it after. */
#define UPDATE_CALLER   "/Kosmos/Programs/system.lua"

#define REGION_BLOCKS   2048u       /* 1 MB: BLOCK_TRANSFER_MOST */
#define WORK_BYTES      (512u * 1024u)

extern const char kosmos_version[];

static long console, blocks, writes;
static uint32_t handle, unit;
static uint8_t *region;             /* what the driver reads into and writes from */
static uint8_t work[WORK_BYTES];

static char beside[64];             /* /Home's partition, or "" */
static uint32_t started_from;       /* the place, or 0 */
static bool came_back, is_new;

static struct bootplace_disk disk;
static struct bootplace place;
static bool found;

/* The work in hand. The worker writes these and the loop reads them. */
enum job { JOB_INSTALL, JOB_BACK, JOB_KEEP, JOB_FINISHED, JOB_LOOK };

static enum job job;
static long worker = -1;
static uint32_t phase, error;       /* read and written atomically */
static uint64_t done, total;
static uint8_t *offered;
static size_t offered_pages;
static struct update_request asked;

static bool ask(long to, uint32_t op, uint32_t which, uint64_t lba, uint32_t count,
                long pass, struct block_reply *out)
{
    struct message msg, rep;
    struct block_request *req = (struct block_request *)(void *)msg.data;

    memset(&msg, 0, sizeof(msg));
    memset(out, 0, sizeof(*out));
    msg.length = sizeof(*req);
    msg.cap_plus_one = pass >= 0 ? (uint32_t)(pass + 1) : 0u;
    req->op = op;
    req->unit = which;
    req->lba = lba;
    req->count = count;
    req->handle = handle;

    if (kosmos_call(to, &msg, &rep) != 0 || rep.length < sizeof(*out)) {
        return false;
    }

    memcpy(out, rep.data, sizeof(*out));
    return out->error == BLOCK_OK;
}

static bool disk_read(void *with, uint64_t lba, uint32_t count, uint8_t *to)
{
    struct block_reply rep;

    (void)with;

    while (count > 0) {
        uint32_t n = count < REGION_BLOCKS ? count : REGION_BLOCKS;

        if (!ask(blocks, BLOCK_OP_READ, unit, lba, n, -1, &rep)) {
            return false;
        }

        memcpy(to, region, (size_t)n * BOOTPLACE_BLOCK);
        to += (size_t)n * BOOTPLACE_BLOCK;
        lba += n;
        count -= n;
    }

    return true;
}

static bool disk_write(void *with, uint64_t lba, uint32_t count, const uint8_t *from)
{
    struct block_reply rep;

    (void)with;

    while (count > 0) {
        uint32_t n = count < REGION_BLOCKS ? count : REGION_BLOCKS;

        memcpy(region, from, (size_t)n * BOOTPLACE_BLOCK);

        if (!ask(writes, BLOCK_OP_WRITE, unit, lba, n, -1, &rep)) {
            return false;
        }

        __atomic_add_fetch(&done, n, __ATOMIC_RELAXED);
        from += (size_t)n * BOOTPLACE_BLOCK;
        lba += n;
        count -= n;
    }

    return true;
}

/* A stick with no command to flush holds nothing back. */
static bool disk_flush(void *with)
{
    struct block_reply rep;

    (void)with;
    return ask(writes, BLOCK_OP_FLUSH, unit, 0, 0, -1, &rep) || rep.error == BLOCK_ERR_NO_FLUSH;
}

/* Finds the stick with the two places, once. */
static bool find(void)
{
    struct block_reply rep;
    uint32_t units;

    if (found) {
        return true;
    }

    (void)ask(blocks, BLOCK_OP_INFO, 0, 0, 0, -1, &rep);
    units = rep.count;

    for (unit = 0; unit < units && !found; unit++) {
        if (!ask(blocks, BLOCK_OP_INFO, unit, 0, 0, -1, &rep) || rep.block_size != BOOTPLACE_BLOCK) {
            continue;
        }

        disk = (struct bootplace_disk){ NULL, rep.blocks, disk_read, disk_write, disk_flush };
        found = bootplace_find(&disk, beside[0] != '\0' ? beside : NULL, &place, work,
                               sizeof(work)) == BOOTPLACE_OK;

        if (found) {
            break;
        }
    }

    return found;
}

static uint32_t from_bootplace(enum bootplace_error e)
{
    switch (e) {
    case BOOTPLACE_OK:      return UPDATE_OK;
    case BOOTPLACE_NONE:    return UPDATE_ERR_NOWHERE;
    case BOOTPLACE_READ:    return UPDATE_ERR_READ;
    case BOOTPLACE_WRITE:   return UPDATE_ERR_WRITE;
    case BOOTPLACE_DIFFERS: return UPDATE_ERR_DIFFERS;
    case BOOTPLACE_ROOM:    return UPDATE_ERR_ROOM;
    }

    return UPDATE_ERR_READ;
}

static uint32_t from_verdict(enum update_verdict v)
{
    switch (v) {
    case UPDATE_GOOD:        return UPDATE_OK;
    case UPDATE_UNSIGNED:    return UPDATE_ERR_SIGNED;
    case UPDATE_MALFORMED:   return UPDATE_ERR_STATED;
    case UPDATE_OTHER_ARCH:  return UPDATE_ERR_ARCH;
    case UPDATE_OLDER:       return UPDATE_ERR_OLDER;
    case UPDATE_WRONG_BYTES: return UPDATE_ERR_BYTES;
    }

    return UPDATE_ERR_STATED;
}

/* The packages' key, or the one this start names (`opt/kosmos/packages-key`). */
static bool the_key(uint8_t key[32])
{
    char named[80] = "";
    const char *text = PACKAGES_KEY;

    if (kosmos_boot_option("opt/kosmos/packages-key", named, sizeof(named) - 1) > 0) {
        text = named;
    }

    if (strlen(text) != 64) {
        return false;
    }

    for (unsigned i = 0; i < 64; i++) {
        char c = text[i];
        int v = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;

        if (v < 0) {
            return false;
        }

        key[i / 2] = (uint8_t)(i % 2 == 0 ? v << 4 : key[i / 2] | v);
    }

    return true;
}

static uint32_t install(void)
{
    struct update_version running, new_one;
    uint8_t key[32];
    uint32_t e;

    if (!the_key(key) || !update_version_from(kosmos_version, strlen(kosmos_version), &running)) {
        return UPDATE_ERR_SIGNED;
    }

    e = from_verdict(update_check(asked.statement, asked.statement_bytes, asked.signature, key,
                                  ARCH, &running, offered, asked.bytes, &new_one));

    if (e != UPDATE_OK) {
        return e;
    }

    if (!find()) {
        return UPDATE_ERR_NOWHERE;
    }

    __atomic_store_n(&done, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&total, asked.bytes / BOOTPLACE_BLOCK, __ATOMIC_RELAXED);
    __atomic_store_n(&phase, UPDATE_WRITING, __ATOMIC_RELEASE);
    return from_bootplace(bootplace_put(&disk, &place, offered, asked.bytes, work, sizeof(work)));
}

/* The other place's Kosmos starts next, if it is whole. */
static uint32_t back(void)
{
    unsigned other;
    enum bootplace_error e;

    if (!find()) {
        return UPDATE_ERR_NOWHERE;
    }

    other = choice_spare(&place.now);
    e = bootplace_whole(&disk, &place, other, work, sizeof(work));

    if (e != BOOTPLACE_OK) {
        return e == BOOTPLACE_DIFFERS ? UPDATE_ERR_EMPTY : from_bootplace(e);
    }

    return from_bootplace(bootplace_keep(&disk, &place, other));
}

/* This start reached the desktop. */
static uint32_t finished(void)
{
    enum bootplace_error e;

    if (!find()) {
        return UPDATE_ERR_NOWHERE;
    }

    e = bootplace_finished(&disk, &place);

    if (e == BOOTPLACE_OK && job == JOB_KEEP) {
        e = bootplace_keep(&disk, &place, started_from);
    }

    return from_bootplace(e);
}

static void work_main(unsigned long arg)
{
    uint32_t e;

    (void)arg;

    if (job == JOB_LOOK) {
        (void)find();
        __atomic_store_n(&phase, UPDATE_IDLE, __ATOMIC_RELEASE);
        kosmos_thread_exit(0);
    }

    if (job == JOB_INSTALL) {
        e = install();
        (void)kosmos_unmap((unsigned long)(uintptr_t)offered, offered_pages);
        offered = NULL;
    } else if (job == JOB_BACK) {
        e = back();
    } else {
        e = finished();
    }

    /* A stick that failed may have been pulled out: it is looked for again. */
    if (e == UPDATE_ERR_READ || e == UPDATE_ERR_WRITE || e == UPDATE_ERR_DIFFERS) {
        found = false;
    }

    say(console, e != UPDATE_OK ? "update: it could not be done\n"
        : job == JOB_INSTALL ? "update: a new Kosmos is on the stick, for the next start\n"
        : job == JOB_BACK ? "update: the Kosmos from before starts next\n"
        : job == JOB_FINISHED ? "update: this start finished\n"
        : "update: this Kosmos is the one to start from now on\n");
    __atomic_store_n(&error, e, __ATOMIC_RELAXED);
    __atomic_store_n(&phase, job == JOB_FINISHED ? UPDATE_IDLE : e != UPDATE_OK ? UPDATE_FAILED
                             : job == JOB_KEEP ? UPDATE_IDLE : UPDATE_READY, __ATOMIC_RELEASE);
    kosmos_thread_exit(0);
}

static bool working(void)
{
    uint32_t now = __atomic_load_n(&phase, __ATOMIC_ACQUIRE);

    return now == UPDATE_CHECKING || now == UPDATE_WRITING;
}

static uint32_t begin(enum job which)
{
    if (worker >= 0) {
        (void)kosmos_thread_wait((unsigned long)worker);
    }

    job = which;
    __atomic_store_n(&error, UPDATE_OK, __ATOMIC_RELAXED);
    __atomic_store_n(&phase, UPDATE_CHECKING, __ATOMIC_RELEASE);
    worker = kosmos_thread_start(work_main, 0);

    if (worker < 0) {
        __atomic_store_n(&phase, UPDATE_IDLE, __ATOMIC_RELEASE);
        return UPDATE_ERR_MEMORY;
    }

    return UPDATE_OK;
}

/* Copies the offered Kosmos out of the caller's region, and starts on it. */
static uint32_t offer(const struct update_request *req, long cap)
{
    long pages = cap < 0 ? -1 : kosmos_mem_size(cap);
    long from;
    uint32_t e;

    if (pages <= 0 || req->bytes == 0 || req->bytes > (uint64_t)pages * KOSMOS_PAGE_SIZE
        || req->statement_bytes > UPDATE_STATEMENT) {
        return UPDATE_ERR_BYTES;
    }

    offered = kosmos_map_bytes((size_t)req->bytes, &offered_pages);

    if (offered == NULL) {
        return UPDATE_ERR_MEMORY;
    }

    from = kosmos_mem_map(cap);

    if (from >= 0) {
        memcpy(offered, (const void *)(uintptr_t)from, (size_t)req->bytes);
        (void)kosmos_share_unmap((unsigned long)from, (unsigned long)pages);
        asked = *req;
        e = begin(JOB_INSTALL);
    } else {
        e = UPDATE_ERR_MEMORY;
    }

    if (e != UPDATE_OK) {
        (void)kosmos_unmap((unsigned long)(uintptr_t)offered, offered_pages);
        offered = NULL;
    }

    return e;
}

static void answer(const struct message *in, uint64_t sender, long cap)
{
    const struct update_request *req = (const struct update_request *)(const void *)in->data;
    struct message out;
    struct update_reply *rep = (struct update_reply *)(void *)out.data;
    struct sender_info who;

    memset(&out, 0, sizeof(out));
    out.tag = in->tag;
    out.length = sizeof(*rep);

    if (in->length != sizeof(*req) || req->op < UPDATE_OP_STATE || req->op > UPDATE_OP_LOOK) {
        rep->error = UPDATE_ERR_BAD_OP;
    } else if (req->op != UPDATE_OP_STATE && working()) {
        rep->error = UPDATE_ERR_BUSY;
    } else if (req->op == UPDATE_OP_INSTALL) {
        rep->error = offer(req, cap);
    } else if (req->op == UPDATE_OP_LOOK) {
        rep->error = found ? UPDATE_OK : begin(JOB_LOOK);
    } else if (req->op == UPDATE_OP_BACK) {
        rep->error = begin(JOB_BACK);
    } else if (req->op == UPDATE_OP_UP) {
        if (kosmos_sender(&who) != 0 || strcmp(who.from, UPDATE_CALLER) != 0) {
            rep->error = UPDATE_ERR_CALLER;
        } else if (started_from != 0) {
            rep->error = begin(is_new ? JOB_KEEP : JOB_FINISHED);
            is_new = false;
        }
    } else {
        rep->error = __atomic_load_n(&error, __ATOMIC_RELAXED);
    }

    rep->phase = __atomic_load_n(&phase, __ATOMIC_ACQUIRE);
    rep->done = __atomic_load_n(&done, __ATOMIC_RELAXED);
    rep->total = __atomic_load_n(&total, __ATOMIC_RELAXED);
    rep->place = started_from;
    rep->back = came_back;

    if (rep->done > rep->total) {
        rep->done = rep->total;
    }

    if (!working() && found) {
        rep->good = place.now.good;
        rep->trying = place.now.trying;
    }

    if (cap >= 0) {
        (void)kosmos_cap_drop(cap);
    }

    (void)kosmos_reply(sender, &out);
}

void updated_server(long endpoint, long blocks_door, long write_door, long console_cap)
{
    struct block_reply rep;
    char word[8] = "";
    long cap = kosmos_mem_create(REGION_BLOCKS * BOOTPLACE_BLOCK / KOSMOS_PAGE_SIZE), at;

    blocks = blocks_door;
    writes = write_door;
    console = console_cap;
    at = cap < 0 ? -1 : kosmos_mem_map(cap);

    if (at < 0 || !ask(blocks, BLOCK_OP_OPEN, 0, 0, 0, cap, &rep)) {
        say(console, "update: the USB driver would not take its buffer\n");
        return;
    }

    region = (uint8_t *)(uintptr_t)at;
    handle = rep.handle;

    if (kosmos_boot_option("opt/kosmos/home", beside, sizeof(beside) - 1) != 36) {
        beside[0] = '\0';
    }

    if (kosmos_boot_option("kosmos-boot/place", word, sizeof(word) - 1) > 0) {
        started_from = word[0] == '1' ? 1u : word[0] == '2' ? 2u : 0u;
    }

    memset(word, 0, sizeof(word));

    if (kosmos_boot_option("kosmos-boot/new", word, sizeof(word) - 1) > 0) {
        is_new = started_from != 0 && word[0] == '1';
        came_back = word[0] == 'b';
    }

    for (;;) {
        static struct message msg;
        uint64_t sender = 0;

        if (kosmos_receive(endpoint, &msg, &sender, 0, 0) != 0) {
            return;
        }

        answer(&msg, sender, (long)msg.cap_plus_one - 1);
    }
}
