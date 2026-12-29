/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * /Home: the disk server, in C (`docs/diskfs.md` step 3).
 *
 * What the Lua disk server's `diskfs_handlers` answered, the same way, on
 * `kfs.c` and speaking `diskproto.h`: a directory's names a page at a time, a file's
 * bytes into the caller's region or a page in the reply, a file written
 * from a region or from the request, removals, renames, folders,
 * attributes, queries, and the disk itself - `.super`, `.device` and
 * `.format`. Underneath, the same things: the kernel's disk or a stick's
 * Kosmos partition behind the USB driver, the device's cost counted, the
 * small reads kept (`diskcache.c`), and a write dated from `/Devices/clock`.
 *
 * **Two things differ, both on purpose** (`docs/diskfs.md`):
 *
 *   - **A query scans what it is asked about** - the folder named and what
 *     is under it - rather than an index of the whole disk built on the
 *     first query. With no index keyed by path, no request has to be put in
 *     the disk's spelling first, which was a second walk of every path.
 *   - **What it says reaches the log.** It is handed the console's endpoint,
 *     so a replayed journal and a blank disk formatted are said, where the
 *     Lua server had no console and its `print` went nowhere.
 *
 * **Two doors** (`docs/keyring.md`, step K3). The endpoint every program is
 * handed reaches `/Home` and nothing else on the volume; a second, made by
 * init and handed to the keyring alone, reaches `/Keyring` and nothing
 * else. A path outside a door's folder is answered as a path that does not
 * exist - it is not there, through that door. The kernel has no wait on two
 * endpoints, so the second door is a thread that receives on it and calls
 * the first with the request stamped by a word only this process knows,
 * drawn from the kernel's entropy (`smbfs.c`'s waiters, the same shape):
 * one thread holds the filesystem and answers both.
 *
 * **Everything it works in is mapped once, when it starts** - the
 * filesystem's two megabytes, the cache, the buffers - rather than static:
 * `init.elf` is one image every process runs, and a static array here would
 * be carried by all of them.
 *
 * **Where a comment here says the Lua server has the reasoning**, it is
 * `init.lua` as it was when `docs/diskfs.md` step 4 removed that server -
 * `git show ef8617ba^:user/init/init.lua` - whose comments are the
 * long-form argument for each of these parts, as `kfs.h` says of `kfs.lua`.
 * They are not repeated here.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "bytes.h"
#include "ended.h"
#include "kosmos.h"
#include "blockproto.h"
#include "diskproto.h"

#include "../init/say.h"
#include "clock_epoch.h"
#include "diskcache.h"
#include "diskdoor.h"
#include "filelock.h"
#include "folderwatch.h"
#include "progcount.h"
#include "drives_decode.h"
#include "kits/partition/partition.h"
#include "kfs.h"
#include "packflat.h"
#include "rowsproto.h"

void diskfs_server(long endpoint, long blocks_read, long blocks_write,
                   long disks_read, long disks_write,
                   long devices, long console, long keyring, long maps_cache,
                   long models);
void sandboxfs_server(long endpoint, long blocks_read, long blocks_write,
                      long disks_read, long disks_write,
                      long devices, long console);
void modelsfs_server(long endpoint, long blocks_read, long blocks_write,
                     long disks_read, long disks_write,
                     long devices, long console);

/* The names a Kosmos disk keeps for itself (the Lua server's `RESERVED`). */
static const char *const RESERVED[] = { ".super", ".format", ".device" };

/* The type a Kosmos partition has in a stick's GPT (`tools/mkusb_image.py`). */
static const char KOSMOS_PARTITION[] = "8A9DC8A8-83CF-4F7F-962B-43157A68F14A";

#define SECTOR          512u
#define STICK_MOST      BLOCK_TRANSFER_MOST
#define WAIT_SECONDS    20u

/* A listing sorts at most this many names; a query holds this many folders,
 * and keeps this much of its answer. */
#define NAMES_MAX       65536u
#define PENDING_BYTES   (64u * 1024u)
#define FOUND_BYTES     (256u * 1024u)

/*
 * Everything that is not a handful of words, mapped at the start.
 */
struct arena {
    struct kfs kfs;
    struct diskcache cache;
    struct packflat stored;
    struct packflat terms;
    uint8_t attrs[KFS_BLOCK];
    uint8_t packed[KFS_BLOCK];
    uint32_t order[NAMES_MAX];
    uint8_t pending[PENDING_BYTES];
    char path[DISK_PATH_MAX * 2];

    /* Zeroes, the most one call moves, for a gap a range write leaves - a
     * sandbox's disk of gigabytes made (`kfs.h`, `zeros`). */
    uint8_t zeros[STICK_MOST];

    /*
     * **A query's whole answer, from one scan**, and what it answered: the
     * folder and the terms, and the disk as it was then. A page after the
     * first is taken from here while nothing has changed - each page
     * scanned the tree again, and an answer of two hundred files was five
     * scans (`testing.md` 18.283).
     */
    uint64_t found_generation;
    uint32_t found_key_len;
    uint32_t found_len, found_count;
    bool found_valid;
    uint8_t found_key[DISK_PATH_MAX + DISK_DATA_MAX];
    char found[FOUND_BYTES];
};

static struct arena *A;

static long console = -1;
static long devices = -1;
/*
 * **The block servers a drive may be on** (`roadmap.md`, *SATA*, A3): the
 * USB driver's sticks and the SATA driver's disks, one protocol on each, a
 * read endpoint to look and a write endpoint to use. Each is opened with a
 * region of its own, since a capability handed over is the server's.
 */
struct blocks_server {
    long        rd, wr;
    const char *called;         /* what the log calls a unit on it */
    long        region;
    uint8_t    *at;
    uint32_t    handle;
};

static struct blocks_server servers[] = {
    { -1, -1, "USB unit ", -1, NULL, 0 },
    { -1, -1, "SATA disk ", -1, NULL, 0 },
};

#define SERVERS (sizeof servers / sizeof servers[0])

static struct kfs_super SB;
static bool mounted_ok;
static bool told_unreadable;

/* Every request that may have changed the disk, counted. */
static uint64_t generation;

/*
 * The doors (step K3): the folder each reaches, and the word each further
 * door's thread stamps on what it forwards, in the message's `tag`. A
 * caller on the first door may put anything in its tag; it cannot put one
 * of these.
 *
 * **A list since 8 October** (`docs/maps.md` M6d): `/Keyring` for the
 * keyring was the only one, and the map's `tiles` server needed the same -
 * a door reaching its cache, `/Home/Cache/Maps`, and nothing else. A root
 * may be several folders deep now. The LLM server's is the third
 * (`docs/xavier.md` X3): `/Home/Models`, the language models, and nothing
 * else on the disk.
 */
static const char HOME_ROOT[] = "Home";

/*
 * **Which drive this process serves** (`docs/linux.md`, L1): `/Home`, or
 * `/Sandboxes` - a partition of its own for guests' disks, so no guest can
 * fill `/Home` (Diego, 14 October 2026: "what if instead /home we crate a
 * new /Sandboxes drive", "that pollutes the home?"). The same server in a
 * second process: the boot word that names its partition, the folder its
 * door reaches, the one a blank partition is formatted with, and what the
 * log calls it. `/Sandboxes` is a stick's partition named by its GUID and
 * nothing else - never the kernel's disk, which is `/Home`'s, and never
 * `usb`, which is the first Kosmos partition and so `/Home`'s too.
 *
 * **And `/Models`** (8 November 2026, `docs/xavier.md`, *Where the models
 * live*): the language models on a drive of their own in the same way, so
 * a model of gigabytes fills its own partition and never `/Home`. A drive
 * like these two is `named`: by its GUID or not there at all, and `tag` is
 * what its lines in the log begin with.
 */
static const char *const HOME_LAYOUT[] = { "/Home", NULL };
static const char *const SANDBOXES_LAYOUT[] = { "/Sandboxes", NULL };
static const char *const MODELS_LAYOUT[] = { "/Models", NULL };

static struct {
    const char *option;
    const char *root;
    const char *const *layout;
    const char *called;
    const char *tag;
    bool named;
} drive = { "opt/kosmos/home", HOME_ROOT, HOME_LAYOUT, "/Home", "disk: ", false };

struct door {
    const char *root;
    long        ep;
    uint64_t    token;
    bool        open;
    uint32_t    caller;     /* who sent what this door is forwarding (D2) */
};

/*
 * **Which programs read and wrote the disk** (`.programs`, Disk Monitor's
 * D2). The caller is `SYS_SENDER`'s - except through a door, where the
 * message reaching the main thread is the door thread's own forward, so the
 * door thread asks who sent it and leaves the answer in `caller`.
 */
static struct progcount programs;

static struct door doors[] = {
    { "Keyring", -1, 0, false, 0 },
    { "Home/Cache/Maps", -1, 0, false, 0 },
    { "Home/Models", -1, 0, false, 0 },
};

#define DOORS (sizeof doors / sizeof doors[0])

static long main_door = -1;

/*
 * ------------------------------------------------------------------------
 * Saying things, to the log.
 * ------------------------------------------------------------------------
 */

static void tell(const char *a, unsigned long n, bool with_n, const char *b)
{
    struct say_line line;

    if (console < 0) {
        return;
    }

    say_begin(&line);
    say_text(&line, drive.tag);
    say_text(&line, a);

    if (with_n) {
        say_dec(&line, n);
    }

    if (b != NULL) {
        say_text(&line, b);
    }

    say_send(console, &line);
}

/* A string into a fixed field, cut and ended. */
static void put_text(char *field, size_t size, const char *text)
{
    size_t n = strlen(text);

    if (n >= size) {
        n = size - 1;
    }

    memcpy(field, text, n);
    field[n] = '\0';
}

/*
 * ------------------------------------------------------------------------
 * The date a write is stamped with (the Lua server's `stamp`, `roadmap.md` 6za
 * step b): `/Devices/clock`'s epoch and how many writes this second has
 * seen, or the counter when there is no clock - the order kept, and no
 * date claimed.
 * ------------------------------------------------------------------------
 */

static uint64_t last_second;
static uint32_t nth;

static uint64_t stamp(void)
{
    uint64_t epoch = clock_epoch(devices);

    if (epoch == 0) {
        return kosmos_ticks();
    }

    if (epoch == last_second) {
        nth++;
    } else {
        last_second = epoch;
        nth = 0;
    }

    return kfs_stamp(epoch, nth);
}

/*
 * ------------------------------------------------------------------------
 * The device: the kernel's disk, or a stick's Kosmos partition behind the
 * USB driver (the Lua server's `stick_home`), with what each costs counted.
 * ------------------------------------------------------------------------
 */

static struct disk_device cost;

static struct {
    bool use;                   /* the drive is on a stick */
    bool have_wanted;
    char wanted[40];            /* one partition, by its own GUID */
    long region;
    uint8_t *at;
    uint32_t handle;
    bool found;
    unsigned server;            /* which of `servers` it is on */
    uint32_t unit;
    uint64_t first, sectors;
    char where[128];
    char flush_why[96];
    uint32_t looks;
    uint32_t stops[DISK_STICK_STEPS];
    uint64_t first_look, found_at;
    bool waited;
    bool automatic;             /* no word: found by what it holds */
    bool decided;               /* the kernel's disk was looked at */
    bool searched_once;         /* no word: the partitions were searched */
} stick;

static struct diskinfo kernel_disk;

/* One request to the USB driver, and whether it was done. */
static bool ask(long endpoint, uint32_t op, uint32_t unit, uint64_t lba,
                uint32_t count, long pass, struct block_reply *out,
                uint32_t *error)
{
    struct message msg, rep;
    struct block_request *req = (struct block_request *)msg.data;

    *error = BLOCK_ERR_DEVICE;

    if (endpoint < 0) {
        return false;
    }

    memset(&msg, 0, sizeof msg);
    msg.length = sizeof *req;
    msg.cap_plus_one = (pass >= 0) ? (uint32_t)(pass + 1) : 0u;
    req->op = op;
    req->unit = unit;
    req->lba = lba;
    req->count = count;
    req->handle = stick.handle;

    if (kosmos_call(endpoint, &msg, &rep) != 0 || rep.length < sizeof *out) {
        return false;
    }

    memcpy(out, rep.data, sizeof *out);
    *error = out->error;
    return out->error == BLOCK_OK;
}

static bool stick_found(void);
static bool blank(void);
static struct kfs_disk dev;

/*
 * Whether the filesystem on the device holds this drive's top folder
 * (`Home`, `Sandboxes` or `Models`). True for a blank one when `fresh`
 * allows formatting it. Reads only.
 */
static bool holds_folder(bool fresh)
{
    uint32_t number;
    struct kfs_inode node;
    const char *top = drive.layout[0];

    diskcache_init(&A->cache, &dev, DISKCACHE_MOST, 4);
    A->kfs.disk.most = STICK_MOST / KFS_BLOCK;

    if (blank()) {
        return fresh;
    }

    return kfs_mount(&A->kfs, &SB) == KFS_OK
           && kfs_find(&A->kfs, &SB, top, strlen(top), &number, &node) == KFS_OK;
}

/*
 * Whether a partition is this drive, when no word names it: tried as the
 * device, then put back. A blank one counts only if it is of Kosmos's
 * type and the drive is `/Home`.
 */
static bool holds_drive(unsigned s, uint32_t u, uint64_t lo, uint64_t hi, bool ours)
{
    bool yes;

    stick.server = s;
    stick.unit = u;
    stick.first = lo;
    stick.sectors = hi - lo + 1;
    stick.found = true;

    yes = holds_folder(ours && !drive.named);

    stick.found = false;
    diskcache_init(&A->cache, &dev, DISKCACHE_MOST, 4);
    return yes;
}

/*
 * The first Kosmos partition on a ready stick; how far each look got.
 *
 * The stick's GPT is read by the Partition Kit, as the drive server reads
 * every drive's - `part_header_check` holds the header to the
 * specification, its array is refused when too large to read at once, and
 * `gpt_partitions` names each used entry with both its GUIDs - rather than
 * by a third reading of the same bytes here.
 */
static bool look(void)
{
    struct block_reply r;
    uint32_t error, stop = 0, units;

    memset(&r, 0, sizeof r);

    if (stick.found) {
        return true;
    }

    /* `/Sandboxes` and `/Models` are named or are not there: never the
     * first one found. */
    if (drive.named && !stick.have_wanted && !stick.automatic) {
        return false;
    }

    stick.looks++;

    if (stick.first_look == 0) {
        stick.first_look = kosmos_ticks();
    }

#define REACHED(n) do { if ((n) > stop) stop = (n); } while (0)

    for (unsigned k = 0; k < SERVERS; k++) {
    unsigned s = stick.automatic ? SERVERS - 1u - k : k;
    struct blocks_server *srv = &servers[s];

    if (srv->rd < 0) {
        continue;
    }

    if (srv->at == NULL) {
        long cap = kosmos_mem_create(STICK_MOST / 4096u);
        long at;

        stick.handle = 0;

        if (cap < 0) {
            REACHED(1);
            continue;
        }

        if (!ask(srv->rd, BLOCK_OP_OPEN, 0, 0, 0, cap, &r, &error)) {
            kosmos_cap_drop(cap);
            REACHED(2);
            continue;
        }

        at = kosmos_mem_map(cap);

        if (at < 0) {
            REACHED(2);
            continue;
        }

        srv->region = cap;
        srv->handle = r.handle;
        srv->at = (uint8_t *)(uintptr_t)at;
    }

    /* What `ask` names and where its reads land: this server's. */
    stick.handle = srv->handle;
    stick.at = srv->at;

    REACHED(3);

    /* How many units have been named: an INFO answers it whether or not the
     * unit it asked about is there (`blockproto.h`). */
    memset(&r, 0, sizeof r);
    ask(srv->rd, BLOCK_OP_INFO, 0, 0, 0, -1, &r, &error);
    units = r.count;

    for (uint32_t u = 0; u < units; u++) {
        struct block_reply info;
        struct drives_part parts[DRIVES_PARTS_MAX];
        struct part_header h;
        unsigned found;
        uint32_t need;

        if (!ask(srv->rd, BLOCK_OP_INFO, u, 0, 0, -1, &info, &error)) {
            REACHED(4);
            continue;
        }

        if (info.block_size != SECTOR) {
            REACHED(5);
            continue;
        }

        if (!ask(srv->rd, BLOCK_OP_READ, u, 1, 1, -1, &r, &error)) {
            REACHED(6);
            continue;
        }

        if (part_header_check(stick.at, SECTOR, 1u, 0u, &h) != PART_OK
            || part_array_bytes(&h) > STICK_MOST) {
            REACHED(7);
            continue;
        }

        need = (uint32_t)((part_array_bytes(&h) + SECTOR - 1) / SECTOR);

        if (!ask(srv->rd, BLOCK_OP_READ, u, h.array_lba, need, -1, &r, &error)) {
            REACHED(8);
            continue;
        }

        REACHED(9);

        /* Used entries only, each ending where it starts or after. */
        found = gpt_partitions(stick.at, need * SECTOR, h.entry_size, h.slots,
                               parts, DRIVES_PARTS_MAX);

        for (unsigned i = 0; i < found; i++) {
            char type[37], own[37];
            uint64_t lo = parts[i].first;
            uint64_t hi = parts[i].first + parts[i].sectors - 1u;

            part_guid_text(parts[i].type_guid, type);
            part_guid_text(parts[i].guid, own);

            /*
             * Kosmos's own partitions, unless one is named by its own GUID:
             * then that one whatever its type, since a partition Windows
             * made for `/Home` is a basic data partition (Diego, 15 November
             * 2026: Windows makes it, `roadmap.md`, *SATA*).
             */
            bool ours = strcmp(type, KOSMOS_PARTITION) == 0;

            if (!ours && !stick.automatic
                && !(stick.have_wanted && strcmp(own, stick.wanted) == 0)) {
                continue;
            }

            if (stick.have_wanted && strcmp(own, stick.wanted) != 0) {
                REACHED(10);
            } else if (hi >= info.blocks) {
                REACHED(11);
            } else if (stick.automatic && !holds_drive(s, u, lo, hi, ours)) {
                REACHED(10);
            } else {
                struct say_line line;

                stick.server = s;
                stick.unit = u;
                stick.first = lo;
                stick.sectors = hi - lo + 1;
                stick.found = true;
                stick.found_at = kosmos_ticks();

                say_begin(&line);
                say_text(&line, "the Kosmos partition on ");
                say_text(&line, srv->called);
                say_dec(&line, u);
                say_text(&line, ", blocks ");
                say_dec(&line, (unsigned long)lo);
                say_text(&line, " to ");
                say_dec(&line, (unsigned long)hi);
                put_text(stick.where, sizeof stick.where, line.text);

                /*
                 * **Ours alone from here** (keyring K7): the driver refuses
                 * these blocks to reads on `/Devices/blocks`, asked on the
                 * write endpoint only this process holds - so `/Keyring` is
                 * no more readable underneath than through the door.
                 */
                {
                    struct block_reply g;
                    uint32_t ignored;

                    if (!ask(srv->wr, BLOCK_OP_GUARD, u, lo,
                             (uint32_t)(hi - lo + 1), -1, &g, &ignored)) {
                        tell("the driver would not keep this drive's partition "
                             "from /Devices/blocks", 0, false, NULL);
                    }
                }

                return true;
            }
        }
    }
    }

    if (stop > 0) {
        stick.stops[stop - 1]++;
    }

#undef REACHED
    return false;
}

/*
 * Looked for on each request until it is found, and waited for once: nothing
 * makes init wait for the USB driver, and naming a stick takes seconds on the
 * ThinkPad (the Lua server's `stick_home` has the whole account).
 */
static bool stick_found(void)
{
    struct schedinfo s;
    unsigned long tenth = 10;

    /* Without a word the disks are searched once, at the first request. */
    if (stick.automatic && stick.searched_once) {
        return stick.found;
    }

    stick.searched_once = stick.automatic;

    if (look()) {
        return true;
    }

    /* Only a word that names a stick says one is coming. Without one, the
     * USB driver has made every stick in at boot a unit before it answers. */
    if (stick.waited || stick.automatic || (drive.named && !stick.have_wanted)) {
        return false;
    }

    stick.waited = true;

    if (kosmos_sched_info(&s) == 0 && s.tick_hz >= 10) {
        tenth = s.tick_hz / 10;
    }

    for (unsigned i = 0; i < WAIT_SECONDS * 10; i++) {
        kosmos_sleep(tenth);

        if (look()) {
            return true;
        }
    }

    return false;
}

/* The disk there is: its sectors and the most one call moves; or why none. */
static bool device(uint64_t *sectors, uint32_t *most, const char **why)
{
    /* No word: the kernel's disk if it is blank or holds `Home`, and
     * otherwise a partition found by what it holds. */
    if (stick.automatic && !stick.use && !stick.decided) {
        stick.decided = true;

        if (kosmos_disk_info(&kernel_disk) != 0 || kernel_disk.sectors == 0
            || !holds_folder(true)) {
            kernel_disk.sectors = 0;
            stick.use = true;
            diskcache_init(&A->cache, &dev, DISKCACHE_MOST, 4);
            say(console, "diskfs: the kernel's disk is not /Home; looking for a partition that is\n");
        }
    }

    if (stick.use) {
        if (!stick_found()) {
            *why = drive.named && stick.automatic
                   ? "no partition on this machine holds this drive"
                   : drive.named && !stick.have_wanted
                   ? "this machine was not started with this drive"
                   : "the USB stick's Kosmos partition is not there yet";
            return false;
        }

        *sectors = stick.sectors;
        *most = STICK_MOST / KFS_BLOCK;
        return true;
    }

    if (kernel_disk.sectors == 0 && kosmos_disk_info(&kernel_disk) != 0) {
        kernel_disk.sectors = 0;
        *why = "this machine has no disk";
        return false;
    }

    if (kernel_disk.sectors == 0) {
        *why = "this machine has no disk";
        return false;
    }

    *sectors = kernel_disk.sectors;
    *most = (kernel_disk.most != 0 ? kernel_disk.most : KFS_BLOCK) / KFS_BLOCK;
    return true;
}

static int stick_io(uint32_t op, uint32_t block, uint32_t count)
{
    struct block_reply r;
    uint32_t error;
    uint64_t sector = (uint64_t)block * KFS_PER_BLOCK;
    uint32_t sectors = count * KFS_PER_BLOCK;

    if (!stick_found() || sector + sectors > stick.sectors
        || (uint64_t)count * KFS_BLOCK > STICK_MOST) {
        return -1;
    }

    return ask(servers[stick.server].wr, op, stick.unit, stick.first + sector,
               sectors, -1, &r, &error) ? 0 : -1;
}

/*
 * Has the disk write out its cache. Returns false when the kernel's disk
 * fails. A stick is asked every time; one that cannot is remembered with the
 * reason, and is still used.
 */
static bool device_flush(void)
{
    struct block_reply f;
    uint32_t error;

    if (!stick.use) {
        return kernel_disk.sectors == 0 || kosmos_disk_flush() == 0;
    }

    if (!stick.found) {
        return true;
    }

    if (!ask(servers[stick.server].wr, BLOCK_OP_FLUSH, stick.unit, 0, 0, -1, &f, &error)
        && (error == BLOCK_ERR_NO_FLUSH || stick.flush_why[0] == '\0')) {
        put_text(stick.flush_why, sizeof stick.flush_why,
                 error == BLOCK_ERR_NO_FLUSH
                 ? "the stick does not do SYNCHRONIZE CACHE"
                 : "the stick failed it, or did not answer");
    }

    return true;
}

static int device_read(void *ctx, uint32_t block, uint32_t count, void *to)
{
    uint64_t began = kosmos_ticks();
    size_t bytes = (size_t)count * KFS_BLOCK;
    int r;

    (void)ctx;

    if (stick.use) {
        r = stick_io(BLOCK_OP_READ, block, count);

        if (r == 0) {
            memcpy(to, stick.at, bytes);
        }
    } else {
        long got = kosmos_disk_read((unsigned long)block * KFS_PER_BLOCK, to, bytes);

        r = (got == (long)bytes) ? 0 : -1;
    }

    cost.read_counter_ticks += kosmos_ticks() - began;
    cost.reads++;
    cost.read_bytes += (r == 0) ? bytes : 0;
    return r;
}

static int device_write(void *ctx, uint32_t block, uint32_t count, const void *from);

/* The device as the filesystem's cache sees it. */
static struct kfs_disk dev = { NULL, device_read, device_write, 1, NULL };

/*
 * Writes blocks. The journal's header is written in order with the rest: the
 * drive's cache is flushed after a commit, so the blocks go in place only
 * once the commit would survive a power cut, and before the commit is marked
 * done, so the mark never gets ahead of the blocks it covers.
 */
static int device_write(void *ctx, uint32_t block, uint32_t count, const void *from)
{
    uint64_t began = kosmos_ticks();
    size_t bytes = (size_t)count * KFS_BLOCK;
    bool header = get_le32(from) == KFS_J_MAGIC;
    bool commit = header && get_le32((const uint8_t *)from + 4) == KFS_J_COMMITTED;
    int r;

    (void)ctx;

    if (header && !commit && !device_flush()) {
        r = -1;
    } else if (stick.use) {
        memcpy(stick.at, from, bytes);
        r = stick_io(BLOCK_OP_WRITE, block, count);
    } else {
        long wrote = kosmos_disk_write((unsigned long)block * KFS_PER_BLOCK, from, bytes);

        r = (wrote == (long)bytes) ? 0 : -1;
    }

    if (r == 0 && commit && !device_flush()) {
        r = -1;
    }

    cost.write_counter_ticks += kosmos_ticks() - began;
    cost.writes++;
    cost.write_bytes += bytes;
    return r;
}

/*
 * ------------------------------------------------------------------------
 * The filesystem, mounted on the first request that needs it.
 * ------------------------------------------------------------------------
 */

/* A disk of all zeros has nothing to lose, and formats itself once. */
static bool blank(void)
{
    if (kfs_read_block(&A->kfs, 0, A->packed) != KFS_OK) {
        return false;
    }

    for (uint32_t i = 0; i < KFS_BLOCK; i++) {
        if (A->packed[i] != 0) {
            return false;
        }
    }

    return true;
}

static bool mounted(void)
{
    uint64_t sectors;
    uint32_t most, replayed;
    const char *why;

    if (mounted_ok) {
        return true;
    }

    if (!device(&sectors, &most, &why)) {
        return false;
    }

    A->kfs.disk.most = most;

    /*
     * **A drive inside the machine is formatted only when a person asks**
     * (Diego, 15 November 2026: a partition Windows made is formatted by
     * `mkfs` naming it, `roadmap.md`, *SATA*). Windows' "do not format"
     * leaves what was there before, which may well be zeros, so a blank
     * block 0 on a SATA disk says nothing about whether it has anything to
     * lose: it is left alone and `mkfs --yes` is the way.
     */
    bool asks = stick.use && stick.found && stick.server == 1;

    if (kfs_mount(&A->kfs, &SB) != KFS_OK) {
        if (!asks && blank()) {
            int r = kfs_mkfs(&A->kfs, sectors, stamp(), drive.layout, &SB);

            if (r != KFS_OK) {
                tell("it is blank and would not format: ", 0, false, kfs_why(r));
                return false;
            }

            tell("it was blank, so it has been formatted", 0, false, NULL);
        } else {
            if (!told_unreadable) {
                told_unreadable = true;
                tell(asks ? "this partition holds no Kosmos filesystem, so it has "
                            "been left alone; `mkfs --yes` makes one"
                          : "there is something on this disk that is not a filesystem "
                            "this understands, so it has been left alone", 0, false, NULL);
            }

            return false;
        }
    }

    /* A write in progress when the power went, finished - and said. */
    if (kfs_recover(&A->kfs, &SB, &replayed) == KFS_OK && replayed > 0) {
        tell("the last write did not finish; ", replayed, true, " block(s) replayed");
    }

    /*
     * **A version 1 disk made version 2** (`kfs.h`): its superblock's
     * version word, once, after the journal - so every node made from now
     * on keeps when it was made, and those made before say they do not know.
     */
    if (SB.version < KFS_VERSION) {
        if (kfs_upgrade(&A->kfs, &SB) == KFS_OK) {
            tell("the disk is kfs version 2 now: what is made on it keeps when", 0, false, NULL);
        } else {
            tell("the disk could not be made kfs version 2; it is read as version 1", 0, false, NULL);
        }
    }

    mounted_ok = true;
    return true;
}

/*
 * ------------------------------------------------------------------------
 * **Grouped commits** (`docs/diskfs.md`, *Grouped commits*; Diego, 15
 * November 2026: "yes, build grouped commits in diskfs").
 *
 * An operation was a transaction of its own, committed before it was
 * answered: the journal, its header, the blocks where they belong and the
 * header again, a stick's cache written out twice - for every write a
 * program made. SQLite under WebKit makes thousands, and one load of The
 * Verge on the M700 was 15,338 writes to the stick, 89 MB and 66.8 s of the
 * 75 (`testing.md` 18.834); everything else that asked `/Home` anything
 * waited behind them.
 *
 * Now an operation is a step of the group that is open, answered when its
 * blocks are held, and the group is committed - one transaction, all of it
 * or none - when a program asks for its writes to be kept (`DISK_OP_FLUSH`,
 * which `fsync` is), when a whole file is replaced (`op_write`: a save),
 * when it holds half the journal, or a second after its first step,
 * whichever is first. A power cut loses the steps since the last
 * commit and never leaves the disk between two of them: the journal makes
 * the group whole as it made an operation whole. What a program reads
 * meanwhile is what it wrote, from the group (`kfs_read_block`).
 * ------------------------------------------------------------------------
 */
#define GROUP_HELD_MOST (KFS_TXN_MAX / 2u)  /* blocks: committed past this */
#define GROUP_MS        1000u               /* a group's longest life */

static uint64_t group_began;                /* the counter at its first step */
static uint64_t counter_hz = 1000000000u;   /* `kosmos_ticks`, a second */
static uint64_t tick_hz = 250u;             /* the scheduler's, a second */

/* The group committed, if one is open; what the commit said. A refusal is
 * said in the log too: steps already answered are what it lost. */
/*
 * Names anything that kept everyone waiting for 50 ms or more: one request
 * is answered at a time. `bytes` is what it moved, 0 for none.
 */
static void say_slow(uint64_t began, const char *what, uint64_t bytes, const char *path)
{
    unsigned long ms = (unsigned long)((kosmos_ticks() - began) * 1000u / counter_hz);
    struct say_line line;

    if (ms < 50 || console < 0) {
        return;
    }

    say_begin(&line);
    say_text(&line, drive.tag);
    say_text(&line, what);
    say_text(&line, " took ");
    say_dec(&line, ms);
    say_text(&line, " ms, ");
    say_dec(&line, (unsigned long)bytes);
    say_text(&line, " bytes ");
    say_text(&line, path);
    say_send(console, &line);
}

static int group_commit(void)
{
    uint64_t began = kosmos_ticks();
    int r;

    if (!A->kfs.open) {
        return KFS_OK;
    }

    r = kfs_commit(&A->kfs, &SB, false);
    say_slow(began, "a commit", 0, "");

    if (r != KFS_OK) {
        struct say_line line;

        say_begin(&line);
        say_text(&line, drive.tag);
        say_text(&line, "a group of writes could not be committed: ");
        say_text(&line, kfs_why(r));
        say_send(console, &line);
    }

    return r;
}

static int group_step(void)
{
    bool was_open = A->kfs.open;
    int r = kfs_step(&A->kfs, &SB);

    if (r == KFS_OK && !was_open) {
        group_began = kosmos_ticks();
    }

    return r;
}

/* A step done: committed with the rest at once when the group is full. */
static int group_after(void)
{
    return A->kfs.held >= GROUP_HELD_MOST ? group_commit() : KFS_OK;
}

/* Scheduler ticks until the open group is due, at least one; 0, wait for
 * ever, when none is open. */
static unsigned long group_wait(void)
{
    uint64_t due, now = kosmos_ticks(), left;

    if (!A->kfs.open) {
        return 0;
    }

    due = group_began + counter_hz * GROUP_MS / 1000u;

    if (now >= due) {
        return 1;
    }

    left = (due - now) * tick_hz / counter_hz;
    return left > 0 ? (unsigned long)left : 1;
}

/*
 * One operation, all of it or none of it: `r` is what `call` said, or the
 * commit's refusal. Everything that changes the disk goes through here. A
 * step that failed is taken back alone; one that would not fit beside the
 * group's others is taken back, the others committed, and it is tried
 * again as the group's first. So is one refused because the disk is full
 * while the group has freed blocks: they are not handed out until it
 * commits, and committing gives them back.
 */
#define ATOMIC(r, call)                                                      \
    do {                                                                     \
        bool first_ = !A->kfs.open;                                          \
                                                                             \
        (r) = group_step();                                                  \
                                                                             \
        if ((r) == KFS_OK) {                                                 \
            (r) = (call);                                                    \
                                                                             \
            if ((r) != KFS_OK) {                                             \
                kfs_step_undo(&A->kfs);                                      \
                                                                             \
                if (((r) == KFS_E_TOO_BIG                                    \
                     || ((r) == KFS_E_FULL && A->kfs.freed_runs > 0))        \
                    && !first_                                               \
                    && ((r) = group_commit()) == KFS_OK                      \
                    && ((r) = group_step()) == KFS_OK) {                     \
                    (r) = (call);                                            \
                                                                             \
                    if ((r) != KFS_OK) {                                     \
                        kfs_step_undo(&A->kfs);                              \
                    }                                                        \
                }                                                            \
            }                                                                \
                                                                             \
            if ((r) == KFS_OK) {                                             \
                (r) = group_after();                                         \
            }                                                                \
        }                                                                    \
    } while (0)

static uint32_t kfs_error(int r)
{
    return DISK_ERR_KFS + (uint32_t)(-r);
}

/* The last part of a path, and its length; none for the root. */
static const char *last_name(const char *path, size_t *len)
{
    const char *end = path + strlen(path);
    const char *at;

    while (end > path && end[-1] == '/') {
        end--;
    }

    at = end;

    while (at > path && at[-1] != '/') {
        at--;
    }

    *len = (size_t)(end - at);
    return *len > 0 ? at : NULL;
}

static bool reserved(const char *name, size_t len)
{
    if (name == NULL) {
        return true;
    }

    for (size_t i = 0; i < sizeof RESERVED / sizeof RESERVED[0]; i++) {
        if (kfs_same_name(name, len, RESERVED[i], strlen(RESERVED[i]))) {
            return true;
        }
    }

    return false;
}

/*
 * ------------------------------------------------------------------------
 * The operations.
 * ------------------------------------------------------------------------
 */

static int order_by_name(const void *a, const void *b)
{
    const uint8_t *x = A->kfs.dir + *(const uint32_t *)a;
    const uint8_t *y = A->kfs.dir + *(const uint32_t *)b;
    uint32_t xn = x[4], yn = y[4];
    int c = memcmp(x + 5, y + 5, xn < yn ? xn : yn);

    return c != 0 ? c : (int)xn - (int)yn;
}

/* The first of the `count` names in order that comes after `last`. */
static uint64_t first_after(uint32_t count, const char *last, uint32_t len)
{
    uint64_t i = 0;

    for (; i < count; i++) {
        const uint8_t *e = A->kfs.dir + A->order[i];
        int c = memcmp(e + 5, last, e[4] < len ? e[4] : len);

        if (c > 0 || (c == 0 && e[4] > len)) {
            break;
        }
    }

    return i;
}

static void op_list(const struct disk_request *rq, struct disk_reply *rp)
{
    uint32_t pos = 0, here, inode, n, count = 0, used = 0;
    uint64_t from = rq->offset;
    const char *name;
    int r = kfs_list(&A->kfs, &SB, rq->path, strlen(rq->path));

    if (r != KFS_OK) {
        rp->error = kfs_error(r);
        return;
    }

    while (here = pos, kfs_dir_next(&A->kfs, &pos, &inode, &name, &n)) {
        if (count == NAMES_MAX) {
            rp->error = kfs_error(KFS_E_DIR_BIG);
            return;
        }

        A->order[count++] = here;
    }

    qsort(A->order, count, sizeof A->order[0], order_by_name);

    if (rq->length > 0 && rq->length <= DISK_DATA_MAX) {
        from = first_after(count, rq->u.data, rq->length);
    }

    for (uint64_t i = from; i < count; i++) {
        const uint8_t *e = A->kfs.dir + A->order[i];

        if (used + e[4] + 1u > DISK_DATA_MAX) {
            rp->more = 1;
            rp->offset = i;
            break;
        }

        memcpy(rp->u.data + used, e + 5, e[4]);
        used += e[4];
        rp->u.data[used++] = '\0';
        rp->count++;
    }

    rp->length = used;
}

/* The caller's region, mapped for this request: its address and size. */
struct region {
    long cap;
    uint8_t *at;
    uint64_t bytes;
};

static bool map_region(long cap, struct region *out)
{
    long pages, at;

    out->cap = cap;
    out->at = NULL;

    if (cap < 0 || (pages = kosmos_mem_size(cap)) <= 0
        || (at = kosmos_mem_map(cap)) < 0) {
        return false;
    }

    out->at = (uint8_t *)(uintptr_t)at;
    out->bytes = (uint64_t)pages * 4096u;
    return true;
}

static void unmap_region(struct region *r)
{
    if (r->at != NULL) {
        kosmos_share_unmap((unsigned long)(uintptr_t)r->at,
                           (unsigned long)(r->bytes / 4096u));
        r->at = NULL;
    }
}

/*
 * Writes a folder's rows into the caller's region (`rowsproto.h`), from
 * row `offset` in name order. Sets `more` when the region fills first.
 */
static void op_rows(const struct disk_request *rq, struct disk_reply *rp, long cap)
{
    struct region region;
    struct rows_head *head;
    struct rows_row *rows;
    uint32_t pos = 0, here, inode, n, count = 0, attrs_len;
    uint64_t low, i;
    const char *name;
    int r;

    r = kfs_list(&A->kfs, &SB, rq->path, strlen(rq->path));
    if (r != KFS_OK) {
        rp->error = kfs_error(r);
        return;
    }

    while (here = pos, kfs_dir_next(&A->kfs, &pos, &inode, &name, &n)) {
        if (count == NAMES_MAX) {
            rp->error = kfs_error(KFS_E_DIR_BIG);
            return;
        }
        A->order[count++] = here;
    }
    qsort(A->order, count, sizeof A->order[0], order_by_name);

    if (!map_region(cap, &region) || region.bytes < sizeof *head) {
        unmap_region(&region);
        rp->error = DISK_ERR_REGION;
        return;
    }

    head = (struct rows_head *)region.at;
    rows = (struct rows_row *)(head + 1);
    *head = (struct rows_head){ .magic = ROWS_MAGIC };
    low = region.bytes < UINT32_MAX ? region.bytes : UINT32_MAX;     /* offsets are 32-bit */

    for (i = rq->offset; i < count; i++) {
        struct rows_row *row = &rows[head->count];
        uint32_t at = A->order[i];
        const struct packflat_value *type = NULL;
        struct kfs_inode node;
        uint64_t epoch;

        kfs_dir_next(&A->kfs, &at, &inode, &name, &n);
        r = kfs_read_inode(&A->kfs, &SB, inode, &node);
        if (r == KFS_OK) r = kfs_read_attrs(&A->kfs, &SB, &node, A->attrs, &attrs_len);
        if (r != KFS_OK) {
            unmap_region(&region);
            rp->error = kfs_error(r);
            return;
        }

        if (attrs_len > 0 && packflat_read(A->attrs, attrs_len, &A->stored) == PACKFLAT_OK) {
            type = packflat_get(&A->stored, "type", 4);
            if (type == NULL || type->type != PACKFLAT_STRING) type = packflat_get(&A->stored, "kind", 4);
            if (type != NULL && type->type != PACKFLAT_STRING) type = NULL;
        }

        if ((uint64_t)(head->count + 1) * sizeof *row + sizeof *head
            + n + (type ? type->len : 0) > low) {
            head->more = 1;
            head->next = i;
            break;
        }

        low -= n;
        memcpy(region.at + low, name, n);
        *row = (struct rows_row){
            .inode = inode, .size = node.size,
            .kind = node.kind == KFS_KIND_DIR ? ROWS_FOLDER : ROWS_FILE,
            .name_at = (uint32_t)low, .name_len = (uint16_t)n, .type_at = (uint32_t)low,
        };
        if (kfs_modified(node.mtime, &epoch)) {
            row->modified = epoch;
            row->flags |= ROWS_DATED;
        }
        if (kfs_created(&node, &epoch)) row->created = epoch;
        if (type != NULL) {
            low -= type->len;
            memcpy(region.at + low, type->text, type->len);
            row->type_at = (uint32_t)low;
            row->type_len = (uint16_t)type->len;
        }
        head->count++;
    }

    rp->count = head->count;
    rp->more = head->more;
    rp->offset = head->next;
    unmap_region(&region);
}

static void op_read(const struct disk_request *rq, struct disk_reply *rp, long cap)
{
    struct kfs_inode node;
    uint32_t number;
    uint64_t placed, want;
    size_t len;
    const char *name = last_name(rq->path, &len);
    int r;

    if (!(rq->flags & DISK_REGION) && name == NULL) {
        rp->error = DISK_ERR_THE_DIRECTORY;
        return;
    }

    r = kfs_find(&A->kfs, &SB, rq->path, strlen(rq->path), &number, &node);

    if (r != KFS_OK) {
        rp->error = kfs_error(r);
        return;
    }

    if (node.kind == KFS_KIND_DIR) {
        rp->error = kfs_error(KFS_E_IS_DIR);
        return;
    }

    rp->size = node.size;
    want = rq->offset < node.size ? node.size - rq->offset : 0;

    if (rq->flags & DISK_REGION) {
        struct region region;

        if (rq->bytes < want) {
            want = rq->bytes;
        }

        if (!map_region(cap, &region) || want > region.bytes) {
            unmap_region(&region);
            rp->error = DISK_ERR_REGION;
            return;
        }

        r = kfs_read_range(&A->kfs, &SB, &node, rq->offset, want, region.at, &placed);
        unmap_region(&region);

        if (r != KFS_OK) {
            rp->error = kfs_error(r);
            return;
        }

        rp->bytes = placed;
        return;
    }

    if (want > DISK_DATA_MAX) {
        want = DISK_DATA_MAX;
        rp->more = 1;
    }

    r = kfs_read_range(&A->kfs, &SB, &node, rq->offset, want, rp->u.data, &placed);

    if (r != KFS_OK) {
        rp->error = kfs_error(r);
        return;
    }

    rp->length = (uint32_t)placed;
    rp->offset = rq->offset + placed;
}

static void op_write(const struct disk_request *rq, struct disk_reply *rp, long cap)
{
    uint32_t number;
    size_t len;
    const char *name = last_name(rq->path, &len);
    int r;

    if (reserved(name, len)) {
        rp->error = DISK_ERR_RESERVED;
        return;
    }

    if (rq->flags & DISK_REGION) {
        struct region region;

        if (!map_region(cap, &region) || rq->bytes > region.bytes) {
            unmap_region(&region);
            rp->error = DISK_ERR_REGION;
            return;
        }

        ATOMIC(r, kfs_store(&A->kfs, &SB, rq->path, strlen(rq->path), region.at,
                            rq->bytes, stamp(), &number));
        unmap_region(&region);
        rp->bytes = rq->bytes;
    } else {
        if (rq->length > DISK_DATA_MAX) {
            rp->error = DISK_ERR_BAD_OP;
            return;
        }

        ATOMIC(r, kfs_store(&A->kfs, &SB, rq->path, strlen(rq->path), rq->u.data,
                            rq->length, stamp(), &number));
        rp->bytes = rq->length;
    }

    /*
     * **A file replaced is a save, and a save is on the disk when it is
     * answered** - the group committed with it (`docs/diskfs.md`, *Grouped
     * commits*). This is what Kosmos's own programs write with: a document,
     * a setting, a picture. What is grouped is what ported code writes, an
     * offset at a time, which asks for its writes to be on the disk with
     * `fsync` as it would anywhere else. Without this, a file saved in
     * Cafesa3D and the machine switched off within the second was gone, and
     * six suites that stop QEMU the moment their work is done said so.
     */
    if (r == KFS_OK) {
        r = group_commit();
    }

    if (r != KFS_OK) {
        rp->error = kfs_error(r);
    }
}

/* A range of a file, written at `offset` (`kfs_store_at`). */
static void op_write_at(const struct disk_request *rq, struct disk_reply *rp, long cap)
{
    uint32_t number;
    size_t len;
    const char *name = last_name(rq->path, &len);
    bool create = (rq->flags & DISK_CREATE) != 0;
    bool cut = (rq->flags & DISK_CUT) != 0;
    /* Over the file where it is, when the range lies inside it. */
    bool over = (rq->flags & DISK_OVER) != 0 && !cut;
    int r;

    if (reserved(name, len)) {
        rp->error = DISK_ERR_RESERVED;
        return;
    }

    /* In place: over the blocks the file has, outside any transaction. */
    if (rq->flags & DISK_IN_PLACE) {
        const void *from = rq->u.data;
        uint64_t bytes = rq->length;
        struct region region = { 0 };

        if (create || cut) {
            rp->error = DISK_ERR_BAD_OP;
            return;
        }

        if (rq->flags & DISK_REGION) {
            if (!map_region(cap, &region) || rq->bytes > region.bytes) {
                unmap_region(&region);
                rp->error = DISK_ERR_REGION;
                return;
            }

            from = region.at;
            bytes = rq->bytes;
        } else if (rq->length > DISK_DATA_MAX) {
            rp->error = DISK_ERR_BAD_OP;
            return;
        }

        r = kfs_place_at(&A->kfs, &SB, rq->path, strlen(rq->path), rq->offset, from, bytes);

        if (rq->flags & DISK_REGION) {
            unmap_region(&region);
        }

        rp->bytes = bytes;

        if (r != KFS_OK) {
            rp->error = kfs_error(r);
        }

        return;
    }

    if (rq->flags & DISK_REGION) {
        struct region region;

        if (!map_region(cap, &region) || rq->bytes > region.bytes) {
            unmap_region(&region);
            rp->error = DISK_ERR_REGION;
            return;
        }

        r = KFS_E_PAST_END;

        if (over) {
            ATOMIC(r, kfs_overwrite(&A->kfs, &SB, rq->path, strlen(rq->path), rq->offset,
                                    region.at, rq->bytes, stamp(), &number));
        }

        if (r == KFS_E_PAST_END || (r == KFS_E_NO_FILE && create)) {
            ATOMIC(r, kfs_store_at(&A->kfs, &SB, rq->path, strlen(rq->path), rq->offset,
                                   region.at, rq->bytes, stamp(), create, cut, &number));
        }

        unmap_region(&region);
        rp->bytes = rq->bytes;
    } else {
        if (rq->length > DISK_DATA_MAX) {
            rp->error = DISK_ERR_BAD_OP;
            return;
        }

        r = KFS_E_PAST_END;

        if (over) {
            ATOMIC(r, kfs_overwrite(&A->kfs, &SB, rq->path, strlen(rq->path), rq->offset,
                                    rq->u.data, rq->length, stamp(), &number));
        }

        if (r == KFS_E_PAST_END || (r == KFS_E_NO_FILE && create)) {
            ATOMIC(r, kfs_store_at(&A->kfs, &SB, rq->path, strlen(rq->path), rq->offset,
                                   rq->u.data, rq->length, stamp(), create, cut, &number));
        }

        rp->bytes = rq->length;
    }

    if (r != KFS_OK) {
        rp->error = kfs_error(r);
    }
}

static struct filelocks locks = { .ended = kosmos_process_ended, .grow = realloc };

static void op_lock(const struct disk_request *rq, struct disk_reply *rp, uint32_t owner)
{
    struct filelock want, held;
    struct kfs_inode node;
    enum filelock_answer answer;
    int r = kfs_find(&A->kfs, &SB, rq->path, strlen(rq->path), &want.file, &node);

    if (r != KFS_OK) {
        rp->error = kfs_error(r);
        return;
    }

    if (owner == 0) {
        rp->error = DISK_ERR_BAD_OP;
        return;
    }

    want.owner = owner;
    want.start = rq->offset;
    want.end = rq->bytes == 0 || rq->bytes > UINT64_MAX - rq->offset ? UINT64_MAX
             : rq->offset + rq->bytes;
    want.kind = (rq->flags & DISK_EXCLUSIVE) ? FILELOCK_EXCLUSIVE
              : (rq->flags & DISK_SHARED) ? FILELOCK_SHARED : FILELOCK_NONE;

    if (rq->flags & DISK_ASK) {
        answer = filelock_blocked(&locks, &want, &held) ? FILELOCK_HELD : FILELOCK_OK;
    } else {
        answer = filelock_set(&locks, &want, &held);
    }

    if (answer == FILELOCK_HELD) {
        rp->error = DISK_ERR_LOCKED;
        rp->offset = held.start;
        rp->bytes = held.end == UINT64_MAX ? 0 : held.end - held.start;
        rp->count = held.owner;
        rp->more = held.kind == FILELOCK_EXCLUSIVE;
    } else if (answer == FILELOCK_NO_MEMORY) {
        rp->error = kfs_error(KFS_E_FULL);
    }
}

static void op_delete(const struct disk_request *rq, struct disk_reply *rp)
{
    size_t len;
    const char *name = last_name(rq->path, &len);
    struct kfs_inode node;
    uint32_t number;
    bool locked;
    int r;

    if (reserved(name, len)) {
        rp->error = DISK_ERR_RESERVED;
        return;
    }

    locked = locks.used > 0
          && kfs_find(&A->kfs, &SB, rq->path, strlen(rq->path), &number, &node) == KFS_OK;

    ATOMIC(r, kfs_unlink(&A->kfs, &SB, rq->path, strlen(rq->path)));

    if (r != KFS_OK) {
        rp->error = kfs_error(r);
    } else if (locked) {
        filelock_forget(&locks, number);
    }
}

static void op_rename(const struct disk_request *rq, struct disk_reply *rp)
{
    size_t len, to_len;
    const char *name = last_name(rq->path, &len);
    const char *to_name;
    int r;

    if (rq->length == 0 || rq->length >= DISK_PATH_MAX
        || memchr(rq->u.to, '\0', rq->length + 1) != rq->u.to + rq->length) {
        rp->error = DISK_ERR_BAD_OP;
        return;
    }

    to_name = last_name(rq->u.to, &to_len);

    if (reserved(name, len) || reserved(to_name, to_len)) {
        rp->error = DISK_ERR_RESERVED;
        return;
    }

    ATOMIC(r, kfs_rename(&A->kfs, &SB, rq->path, strlen(rq->path), rq->u.to,
                         rq->length));

    if (r != KFS_OK) {
        rp->error = kfs_error(r);
    }
}

static void op_mkdir(const struct disk_request *rq, struct disk_reply *rp)
{
    int r;

    ATOMIC(r, kfs_mkdir(&A->kfs, &SB, rq->path, strlen(rq->path), stamp()));

    if (r != KFS_OK) {
        rp->error = kfs_error(r);
    }
}

static void node_facts(const struct kfs_inode *node, struct disk_node *out)
{
    uint64_t epoch;

    out->kind = node->kind;
    out->extents = node->extents;
    out->size = node->size;
    out->mtime = node->mtime;
    out->dated = kfs_modified(node->mtime, &epoch) ? 1u : 0u;
    out->modified = out->dated ? epoch : 0;
    out->created = kfs_created(node, &epoch) ? (uint32_t)epoch : 0u;
}

static void op_getattr(const struct disk_request *rq, struct disk_reply *rp)
{
    struct kfs_inode node;
    uint32_t number, len32;
    size_t len;
    const char *name = last_name(rq->path, &len);
    int r;

    if (reserved(name, len)) {
        rp->node.kind = DISK_KIND_DEVICE;
        return;
    }

    if (!mounted()) {
        rp->error = DISK_ERR_NO_FS;
        return;
    }

    r = kfs_find(&A->kfs, &SB, rq->path, strlen(rq->path), &number, &node);

    if (r == KFS_OK) {
        r = kfs_read_attrs(&A->kfs, &SB, &node, A->attrs, &len32);
    }

    if (r != KFS_OK) {
        rp->error = kfs_error(r);
        return;
    }

    node_facts(&node, &rp->node);

    if (rq->offset < len32) {
        uint64_t n = len32 - rq->offset;

        if (n > DISK_DATA_MAX) {
            n = DISK_DATA_MAX;
            rp->more = 1;
        }

        memcpy(rp->u.data, A->attrs + rq->offset, (size_t)n);
        rp->length = (uint32_t)n;
        rp->offset = rq->offset + n;
    }
}

/* Whether a key is the string `name`. */
static bool key_is(const struct packflat_value *k, const char *name)
{
    size_t n = strlen(name);

    return k->type == PACKFLAT_STRING && k->len == n && memcmp(k->text, name, n) == 0;
}

/* What a node is, which is not stored: refused as an attribute to set. */
static bool derived(const struct packflat_value *k, const struct kfs_inode *node)
{
    return key_is(k, "size") || key_is(k, "mtime") || key_is(k, "extents")
           || key_is(k, "created")
           || (key_is(k, "kind") && node->kind == KFS_KIND_DIR);
}

/* The stored attributes and the changes, merged: "" takes a name out. */
static int merge_attrs(const struct kfs_super *sb, uint32_t number,
                       struct kfs_inode *node)
{
    size_t len;
    int r;

    for (uint32_t i = 0; i < A->terms.count; i++) {
        const struct packflat_value *k = &A->terms.key[i];
        const struct packflat_value *v = &A->terms.value[i];

        if (k->type != PACKFLAT_STRING) {
            return KFS_E_NOT_ATTRS;
        }

        r = packflat_set(&A->stored, k->text, k->len,
                         (v->type == PACKFLAT_STRING && v->len == 0) ? NULL : v);

        if (r != PACKFLAT_OK) {
            return KFS_E_ATTRS_BIG;
        }
    }

    if (packflat_write(&A->stored, A->packed, KFS_BLOCK - 4, &len) != PACKFLAT_OK) {
        return KFS_E_ATTRS_BIG;
    }

    /* An empty table is no attributes at all, and gives its block back. */
    return kfs_write_attrs(&A->kfs, sb, number, node, A->packed,
                           A->stored.count == 0 ? 0 : (uint32_t)len);
}

static void op_setattr(const struct disk_request *rq, struct disk_reply *rp)
{
    struct kfs_inode node;
    uint32_t number, len32;
    size_t len;
    const char *name = last_name(rq->path, &len);
    int r;

    if (reserved(name, len)) {
        rp->error = DISK_ERR_RESERVED;
        return;
    }

    if (rq->length > DISK_DATA_MAX
        || packflat_read(rq->u.data, rq->length, &A->terms) != PACKFLAT_OK) {
        rp->error = DISK_ERR_NOT_FLAT;
        return;
    }

    r = kfs_find(&A->kfs, &SB, rq->path, strlen(rq->path), &number, &node);

    if (r == KFS_OK) {
        r = kfs_read_attrs(&A->kfs, &SB, &node, A->attrs, &len32);
    }

    if (r != KFS_OK) {
        rp->error = kfs_error(r);
        return;
    }

    /* Refused whole, and before anything is written (the Lua server has
     * why). */
    for (uint32_t i = 0; i < A->terms.count; i++) {
        const struct packflat_value *k = &A->terms.key[i];

        if (derived(k, &node)) {
            uint32_t n = k->len < DISK_DATA_MAX ? k->len : DISK_DATA_MAX;

            memcpy(rp->u.data, k->text, n);
            rp->length = n;
            rp->error = DISK_ERR_DERIVED;
            return;
        }
    }

    if (len32 == 0) {
        A->stored.count = 0;
    } else if (packflat_read(A->attrs, len32, &A->stored) != PACKFLAT_OK) {
        rp->error = DISK_ERR_NOT_FLAT;
        return;
    }

    ATOMIC(r, merge_attrs(&SB, number, &node));

    if (r != KFS_OK) {
        rp->error = r == KFS_E_ATTRS_BIG ? DISK_ERR_ATTRS_BIG : kfs_error(r);
    }
}

/*
 * ------------------------------------------------------------------------
 * A query: everything under the path asked about whose attributes are the
 * terms' values, compared as Lua's `tostring` writes each - what the index
 * compared - with the node's facts over what is stored: its kind, size,
 * stamp, date, extents and name.
 * ------------------------------------------------------------------------
 */

static size_t fact_text(const char *key, uint32_t key_len,
                        const struct kfs_inode *node, const char *name,
                        size_t name_len, bool *known, char *out)
{
    struct packflat_value v;
    uint64_t epoch;

#define IS(word) (key_len == sizeof(word) - 1 && memcmp(key, word, key_len) == 0)
    *known = true;

    if (IS("size")) {
        v = packflat_int((int64_t)node->size);
    } else if (IS("mtime")) {
        v = packflat_int((int64_t)node->mtime);
    } else if (IS("extents")) {
        v = packflat_int((int64_t)node->extents);
    } else if (IS("modified")) {
        if (!kfs_modified(node->mtime, &epoch)) {
            memcpy(out, "nil", 3);
            return 3;
        }

        v = packflat_int((int64_t)epoch);
    } else if (IS("created")) {
        if (!kfs_created(node, &epoch)) {
            memcpy(out, "nil", 3);
            return 3;
        }

        v = packflat_int((int64_t)epoch);
    } else if (IS("name")) {
        v = packflat_string(name, name_len);
    } else if (IS("kind") && node->kind == KFS_KIND_DIR) {
        v = packflat_string("directory", 9);
    } else {
        *known = false;
        return 0;
    }
#undef IS

    return packflat_text(&v, out, 64 + KFS_NAME_MAX);
}

/*
 * Whether a node answers every term. **What is stored is read only when a
 * term asks for it**: a query by name, size or kind of folder never reads an
 * attribute block, which was a disk read for every file that had one.
 */
static bool matches(const struct kfs_inode *node, const char *name, size_t name_len)
{
    char want[DISK_DATA_MAX + 1], have[DISK_DATA_MAX + 1];
    uint32_t len32;
    bool stored = false, read = false;

    for (uint32_t i = 0; i < A->terms.count; i++) {
        const struct packflat_value *k = &A->terms.key[i];
        const struct packflat_value *v;
        size_t want_len = packflat_text(&A->terms.value[i], want, DISK_DATA_MAX);
        size_t have_len;
        bool known;

        have_len = fact_text(k->text, k->len, node, name, name_len, &known, have);

        if (!known && !read) {
            read = true;
            stored = node->attrs != 0
                     && kfs_read_attrs(&A->kfs, &SB, node, A->attrs, &len32) == KFS_OK
                     && len32 > 0
                     && packflat_read(A->attrs, len32, &A->stored) == PACKFLAT_OK;
        }

        if (!known) {
            v = stored ? packflat_get(&A->stored, k->text, k->len) : NULL;

            if (v != NULL) {
                have_len = packflat_text(v, have, DISK_DATA_MAX);
            } else if (k->len == 4 && memcmp(k->text, "kind", 4) == 0) {
                memcpy(have, "file", 4);
                have_len = 4;
            } else {
                memcpy(have, "nil", 3);
                have_len = 3;
            }
        }

        if (have_len != want_len || memcmp(have, want, want_len) != 0) {
            return false;
        }
    }

    return true;
}

/* A path onto the query's list of folders still to visit. */
static bool push_folder(uint32_t *top, uint32_t inode, const char *path, size_t len)
{
    if (*top + 6 + len > PENDING_BYTES) {
        return false;
    }

    memcpy(A->pending + *top, path, len);
    *top += (uint32_t)len;
    memcpy(A->pending + *top, &inode, 4);
    *top += 4;
    A->pending[(*top)++] = (uint8_t)(len & 0xff);
    A->pending[(*top)++] = (uint8_t)(len >> 8);
    return true;
}

static void pop_folder(uint32_t *top, uint32_t *inode, char *path, size_t *len)
{
    *len = (size_t)A->pending[*top - 2] | (size_t)A->pending[*top - 1] << 8;
    *top -= 2;
    memcpy(inode, A->pending + *top - 4, 4);
    *top -= 4;
    *top -= (uint32_t)*len;
    memcpy(path, A->pending + *top, *len);
    path[*len] = '\0';
}

/* A match, kept with the answer; false when the answer is full. */
static bool answer_path(const char *path, size_t len)
{
    if (A->found_len + len + 1 > FOUND_BYTES) {
        return false;
    }

    memcpy(A->found + A->found_len, path, len);
    A->found_len += (uint32_t)len;
    A->found[A->found_len++] = '\0';
    A->found_count++;
    return true;
}

/* A page of the kept answer, from its `offset`th path. */
static void answer_page(const struct disk_request *rq, struct disk_reply *rp)
{
    uint32_t at = 0;

    for (uint64_t i = 0; i < rq->offset && at < A->found_len; i++) {
        at += (uint32_t)strlen(A->found + at) + 1;
    }

    for (uint64_t i = rq->offset; at < A->found_len; i++) {
        uint32_t n = (uint32_t)strlen(A->found + at) + 1;

        if (rp->length + n > DISK_DATA_MAX) {
            rp->more = 1;
            rp->offset = i;
            return;
        }

        memcpy(rp->u.data + rp->length, A->found + at, n);
        rp->length += n;
        rp->count++;
        at += n;
    }
}

/* The whole answer to the terms in `A->terms` under `rq->path`, kept. */
static uint32_t scan(const struct disk_request *rq)
{
    struct kfs_inode node;
    uint32_t number, top = 0;
    size_t len, name_len;
    const char *name;
    char *path = A->path;
    int r;

    A->found_len = A->found_count = 0;
    r = kfs_find(&A->kfs, &SB, rq->path, strlen(rq->path), &number, &node);

    if (r != KFS_OK) {
        return kfs_error(r);
    }

    /* The disk's spelling of where it starts, which every answer begins with. */
    len = kfs_spelled(&A->kfs, &SB, rq->path, strlen(rq->path), false, path);

    while (len > 0 && path[len - 1] == '/') {
        len--;
    }

    path[len] = '\0';
    name = last_name(path, &name_len);

    if (name != NULL && matches(&node, name, name_len) && !answer_path(path, len)) {
        return DISK_ERR_ANSWERS;
    }

    if (node.kind != KFS_KIND_DIR) {
        return DISK_OK;
    }

    if (!push_folder(&top, number, path, len)) {
        return DISK_ERR_SEARCH;
    }

    while (top > 0) {
        uint32_t pos = 0, inode, n, folder;
        size_t base;
        const char *entry;

        pop_folder(&top, &folder, path, &base);

        if (kfs_read_inode(&A->kfs, &SB, folder, &node) != KFS_OK
            || kfs_open_dir(&A->kfs, &SB, &node) != KFS_OK) {
            continue;
        }

        while (kfs_dir_next(&A->kfs, &pos, &inode, &entry, &n)) {
            struct kfs_inode child;

            if (base + 1 + n >= DISK_PATH_MAX * 2) {
                continue;
            }

            path[base] = '/';
            memcpy(path + base + 1, entry, n);
            path[base + 1 + n] = '\0';

            if (kfs_read_inode(&A->kfs, &SB, inode, &child) != KFS_OK
                || child.kind == KFS_KIND_FREE) {
                continue;
            }

            if (matches(&child, entry, n) && !answer_path(path, base + 1 + n)) {
                return DISK_ERR_ANSWERS;
            }

            if (child.kind == KFS_KIND_DIR
                && !push_folder(&top, inode, path, base + 1 + n)) {
                return DISK_ERR_SEARCH;
            }
        }
    }

    return DISK_OK;
}

static void op_query(const struct disk_request *rq, struct disk_reply *rp)
{
    size_t plen = strlen(rq->path);
    uint32_t key_len = (uint32_t)(plen + 1 + rq->length);
    bool same;

    if (rq->length > DISK_DATA_MAX
        || packflat_read(rq->u.data, rq->length, &A->terms) != PACKFLAT_OK) {
        rp->error = DISK_ERR_NOT_FLAT;
        return;
    }

    for (uint32_t i = 0; i < A->terms.count; i++) {
        if (A->terms.key[i].type != PACKFLAT_STRING) {
            rp->error = DISK_ERR_NOT_FLAT;
            return;
        }
    }

    if (A->terms.count == 0) {
        return;
    }

    /* The same question of the same disk, past its first page: kept. */
    same = A->found_valid && rq->offset > 0 && A->found_generation == generation
           && A->found_key_len == key_len
           && memcmp(A->found_key, rq->path, plen + 1) == 0
           && memcmp(A->found_key + plen + 1, rq->u.data, rq->length) == 0;

    if (!same) {
        uint32_t r = scan(rq);

        A->found_valid = r == DISK_OK;

        if (r != DISK_OK) {
            rp->error = r;
            return;
        }

        memcpy(A->found_key, rq->path, plen + 1);
        memcpy(A->found_key + plen + 1, rq->u.data, rq->length);
        A->found_key_len = key_len;
        A->found_generation = generation;
    }

    answer_page(rq, rp);
}

/*
 * ------------------------------------------------------------------------
 * The disk itself.
 * ------------------------------------------------------------------------
 */

static void op_super(struct disk_reply *rp)
{
    struct disk_super *s = &rp->u.super;
    uint64_t sectors;
    uint32_t most;
    const char *why;

    s->searched = stick.use ? 1u : 0u;
    s->looks = stick.looks;
    memcpy(s->stops, stick.stops, sizeof s->stops);
    s->first = stick.first_look;
    s->found = stick.found_at;
    put_text(s->where, sizeof s->where, stick.where);
    put_text(s->flush_why, sizeof s->flush_why, stick.flush_why);

    if (!device(&sectors, &most, &why)) {
        put_text(s->why, sizeof s->why, why);
        return;
    }

    s->present = 1;
    s->sectors = sectors;
    s->sector_size = stick.use ? SECTOR : kernel_disk.sector_size;
    s->bytes = sectors * s->sector_size;

    if (!mounted()) {
        put_text(s->why, sizeof s->why, "not a kosmos filesystem");
        return;
    }

    s->formatted = 1;
    s->magic = SB.magic;
    s->version = SB.version;
    s->block_size = SB.block_size;
    s->blocks = SB.blocks;
    s->bitmap_at = SB.bitmap_at;
    s->bitmap_blocks = SB.bitmap_blocks;
    s->inodes_at = SB.inodes_at;
    s->inode_count = SB.inode_count;
    s->journal_at = SB.journal_at;
    s->data_at = SB.data_at;
    s->created = SB.created;

    /* Counted out of the bitmap; absent rather than zero when it will not read. */
    if (kfs_free_blocks(&A->kfs, &SB, &s->free_blocks) == KFS_OK) {
        s->free_known = 1;
    } else {
        put_text(s->free_why, sizeof s->free_why, "the bitmap would not read");
    }
}

/* The filesystem's size and its free bytes, through any door. */
static void op_room(struct disk_reply *rp)
{
    uint64_t free_blocks;
    int r = kfs_free_blocks(&A->kfs, &SB, &free_blocks);

    if (r != KFS_OK) {
        rp->error = kfs_error(r);
        return;
    }

    rp->size = (uint64_t)SB.blocks * SB.block_size;
    rp->bytes = free_blocks * SB.block_size;
}

static void op_device(struct disk_reply *rp)
{
    rp->u.device = cost;
    rp->u.device.cache_hits = A->cache.hits;
    rp->u.device.cache_misses = A->cache.misses;
}

static void op_format(const struct disk_request *rq, struct disk_reply *rp)
{
    static const char words[] = "yes, erase it";
    uint64_t sectors;
    uint32_t most;
    const char *why;
    int r;

    if (rq->length != sizeof words - 1 || memcmp(rq->u.data, words, rq->length) != 0) {
        rp->error = DISK_ERR_WORDS;
        return;
    }

    if (!device(&sectors, &most, &why)) {
        rp->error = DISK_ERR_NO_DISK;
        put_text(rp->u.data, DISK_DATA_MAX, why);
        rp->length = (uint32_t)strlen(rp->u.data);
        return;
    }

    A->kfs.disk.most = most;
    kfs_rollback(&A->kfs);              /* a group of the disk that goes */
    diskcache_clear(&A->cache);
    r = kfs_mkfs(&A->kfs, sectors, stamp(), drive.layout, &SB);

    if (r != KFS_OK) {
        mounted_ok = false;
        rp->error = kfs_error(r);
        return;
    }

    mounted_ok = true;
    locks.used = 0;
    op_super(rp);
}

/*
 * ------------------------------------------------------------------------
 * The loop.
 * ------------------------------------------------------------------------
 */

/*
 * **Folders that tell** (`folderwatch.c`, `docs/pulses.md` P4): a window
 * showing a folder hands its pulse here with a code, and every change of a
 * name in that folder pulses it - so Tracker shows a file the moment
 * another program writes it, and nothing lists a folder on a clock.
 */
static long watch_pulse(long cap, uint32_t code, uint64_t value)
{
    return kosmos_pulse(cap, code, value);
}

static void watch_drop(long cap)
{
    (void)kosmos_cap_drop(cap);
}

static struct folderwatch watches = { .pulse = watch_pulse, .drop = watch_drop, .grow = realloc };

/* Who is asking: a door forwards for its caller, which it left in `caller`. */
static uint32_t asker(const struct door *through)
{
    struct sender_info who;

    if (through != NULL) {
        return through->caller;
    }

    return kosmos_sender(&who) == 0 ? (uint32_t)who.id : 0;
}

static void answer(const struct message *msg, uint64_t sender)
{
    static struct message out;
    const struct disk_request *rq = (const struct disk_request *)msg->data;
    struct disk_reply *rp = (struct disk_reply *)out.data;
    long cap = msg->cap_plus_one ? (long)msg->cap_plus_one - 1 : -1;
    const struct door *through = NULL;
    uint64_t began = kosmos_ticks();
    int r_flush;

    for (size_t d = 0; d < DOORS && msg->tag != 0; d++) {
        if (doors[d].open && msg->tag == doors[d].token) {
            through = &doors[d];
        }
    }

    memset(&out, 0, sizeof out);
    out.length = sizeof *rp;

    if (msg->length != sizeof *rq || memchr(rq->path, '\0', DISK_PATH_MAX) == NULL) {
        rp->error = DISK_ERR_BAD_OP;
    } else if (!disk_door_allows(rq, through ? through->root : drive.root, through != NULL)) {
        /* A path: not there, through this door. The disk itself: not this
         * door's to ask about. */
        bool disk = rq->op == DISK_OP_SUPER || rq->op == DISK_OP_DEVICE
                 || rq->op == DISK_OP_FORMAT;

        rp->error = disk ? DISK_ERR_BAD_OP : kfs_error(KFS_E_NO_FILE);
    } else if (rq->op == DISK_OP_SUPER) {
        op_super(rp);
    } else if (rq->op == DISK_OP_DEVICE) {
        op_device(rp);
    } else if (rq->op == DISK_OP_PROGRAMS) {
        rp->count = progcount_page(&programs, (unsigned)rq->offset,
                                   (struct disk_program *)(void *)rp->u.data,
                                   DEVICE_PROGRAMS_PAGE, &rp->more);
        rp->length = rp->count * (uint32_t)sizeof(struct disk_program);
    } else if (rq->op == DISK_OP_FORMAT) {
        op_format(rq, rp);
    } else if (rq->op == DISK_OP_GETATTR) {
        op_getattr(rq, rp);
    } else if (!mounted()) {
        rp->error = DISK_ERR_NO_FS;
    } else {
        switch (rq->op) {
        case DISK_OP_LIST:    op_list(rq, rp); break;
        case DISK_OP_ROOM:    op_room(rp); break;
        case DISK_OP_READ:    op_read(rq, rp, cap); break;
        case DISK_OP_ROWS:    op_rows(rq, rp, cap); break;
        case DISK_OP_WRITE:   op_write(rq, rp, cap); break;
        case DISK_OP_WRITE_AT: op_write_at(rq, rp, cap); break;
        case DISK_OP_DELETE:  op_delete(rq, rp); break;
        case DISK_OP_RENAME:  op_rename(rq, rp); break;
        case DISK_OP_MKDIR:   op_mkdir(rq, rp); break;
        case DISK_OP_SETATTR: op_setattr(rq, rp); break;
        case DISK_OP_QUERY:   op_query(rq, rp); break;
        case DISK_OP_FLUSH:
            /* What `fsync` is: the group committed, then the disk's own
             * cache written out. */
            r_flush = group_commit();

            if (!device_flush() && r_flush == KFS_OK) {
                r_flush = KFS_E_DISK;
            }

            if (r_flush != KFS_OK) {
                rp->error = kfs_error(r_flush);
            }

            break;
        case DISK_OP_WATCH:
            if (cap < 0 || !folderwatch_add(&watches, rq->path, cap, (uint32_t)rq->offset,
                                            asker(through))) {
                rp->error = DISK_ERR_BAD_OP;
            } else {
                cap = -1;                   /* kept by the watch, not let go below */
            }
            break;
        case DISK_OP_LOCK:
            op_lock(rq, rp, asker(through));
            break;
        case DISK_OP_UNWATCH:
            folderwatch_remove(&watches, (uint32_t)rq->offset, asker(through));
            break;
        default:              rp->error = DISK_ERR_BAD_OP; break;
        }
    }

    /* A read or a write answered, put to its program's row: what it was
     * given or what it gave - a small read's bytes are in `length`, one into
     * a region in `bytes`, and a write says `bytes` either way. */
    if (rp->error == 0 && (rq->op == DISK_OP_READ || rq->op == DISK_OP_WRITE
                           || rq->op == DISK_OP_WRITE_AT)) {
        struct sender_info who;
        bool wrote = rq->op != DISK_OP_READ;
        uint64_t bytes = wrote ? rp->bytes
                       : ((rq->flags & DISK_REGION) ? rp->bytes : rp->length);

        if (through != NULL) {
            progcount_note(&programs, through->caller, wrote, bytes, rq->path);
        } else if (kosmos_sender(&who) == 0) {
            progcount_note(&programs, who.id, wrote, bytes, rq->path);
        }
    }

    /* Anything that may have changed the disk makes a kept answer stale. */
    if (rq->op == DISK_OP_WRITE
        || (rq->op == DISK_OP_WRITE_AT && !(rq->flags & DISK_IN_PLACE))
        || rq->op == DISK_OP_DELETE
        || rq->op == DISK_OP_RENAME || rq->op == DISK_OP_MKDIR || rq->op == DISK_OP_SETATTR
        || rq->op == DISK_OP_FORMAT) {
        generation++;

        /* And a change that happened is told to the folder's watchers -
         * a rename's destination's too, when it went to another folder. */
        if (rp->error == 0 && rq->op != DISK_OP_FORMAT) {
            (void)folderwatch_changed(&watches, rq->path);

            if (rq->op == DISK_OP_RENAME && rq->length < DISK_PATH_MAX
                && memchr(rq->u.to, '/', rq->length) != NULL) {
                char to[DISK_PATH_MAX];

                memcpy(to, rq->u.to, rq->length);
                to[rq->length] = '\0';
                (void)folderwatch_changed(&watches, to);
            }
        }
    }

    /* A region handed over is given back on every path, answered or not. */
    if (cap >= 0) {
        kosmos_cap_drop(cap);
    }

    (void)kosmos_reply(sender, &out);

    if (rp->error != DISK_ERR_BAD_OP) {
        say_slow(began, rq->op == DISK_OP_READ ? "a read"
                 : rq->op == DISK_OP_WRITE || rq->op == DISK_OP_WRITE_AT ? "a write"
                 : rq->op == DISK_OP_FLUSH ? "a flush"
                 : rq->op == DISK_OP_GETATTR ? "an attributes request"
                 : rq->op == DISK_OP_LIST || rq->op == DISK_OP_ROWS ? "a listing"
                 : rq->op == DISK_OP_QUERY ? "a query" : "a request", rp->bytes, rq->path);
    }
}

/*
 * A further door: what arrives on it, forwarded to the first stamped with
 * its word, and the answer handed back. A region that came with a request
 * goes on with it, and this thread's own copy is let go once it is answered.
 */
static void door_main(unsigned long which)
{
    static struct message in[DOORS], back[DOORS];
    struct door *d = &doors[which];

    for (;;) {
        uint64_t caller = 0;
        long cap;

        if (kosmos_receive(d->ep, &in[which], &caller, 0, 0) != 0) {
            return;
        }

        cap = in[which].cap_plus_one ? (long)in[which].cap_plus_one - 1 : -1;

        /*
         * **A shut door still answers** (`roadmap.md`, *A disk door shut*):
         * with no word of its own it may not forward, and a door nobody
         * received on held its caller for good - the LLM server, at its
         * first request, on a QEMU with no entropy. So it says no, and why.
         */
        if (!d->open) {
            static const char why[] = "this door to the disk is shut: there was no entropy for its word";
            struct disk_reply *rp = (struct disk_reply *)(void *)back[which].data;

            memset(&back[which], 0, sizeof back[which]);
            back[which].length = sizeof *rp;
            rp->error = DISK_ERR_NO_DISK;
            rp->length = sizeof why - 1;
            memcpy(rp->u.data, why, sizeof why - 1);

            if (cap >= 0) {
                kosmos_cap_drop(cap);
            }

            (void)kosmos_reply(caller, &back[which]);
            continue;
        }
        in[which].tag = d->token;

        /* Who is really asking: the main thread will see this thread. */
        {
            struct sender_info who;

            d->caller = kosmos_sender(&who) == 0 ? who.id : 0;
        }

        if (kosmos_call(main_door, &in[which], &back[which]) != 0) {
            memset(&back[which], 0, sizeof back[which]);
            back[which].length = sizeof(struct disk_reply);
            ((struct disk_reply *)back[which].data)->error = DISK_ERR_BAD_OP;
        }

        if (cap >= 0) {
            kosmos_cap_drop(cap);
        }

        (void)kosmos_reply(caller, &back[which]);
    }
}

static void serve(long endpoint, long read_ep, long write_ep, long disks_read_ep,
                  long disks_write_ep, long devices_ep,
                  long console_ep, long keyring_ep, long maps_cache_ep, long models_ep)
{
    long at = kosmos_map((sizeof(struct arena) + 4095u) / 4096u);
    char home[64];
    long n;

    servers[0].rd = read_ep;
    servers[0].wr = write_ep;
    servers[1].rd = disks_read_ep;
    servers[1].wr = disks_write_ep;
    devices = devices_ep;
    console = console_ep;

    if (at < 0) {
        say(console, "diskfs: no memory to work in\n");
        return;
    }

    A = (struct arena *)(uintptr_t)at;

    /*
     * `/Home` with no word, or `search`: found by what a partition holds.
     * `usb` is the first Kosmos partition on a stick, and a GUID that one
     * partition. Init starts `/Sandboxes` and `/Models` only on a word,
     * a GUID or `search`.
     */
    n = kosmos_boot_option(drive.option, home, sizeof home - 1);

    if (drive.named) {
        stick.use = true;
    }

    if (n > 0) {
        home[n < (long)sizeof home ? n : (long)sizeof home - 1] = '\0';
    }

    stick.automatic = n <= 0 || strcmp(home, "search") == 0;

    if (n > 0 && !stick.automatic) {
        if (strcmp(home, "usb") == 0 && !drive.named) {
            stick.use = true;
        } else if (strlen(home) == 36) {
            stick.use = true;
            stick.have_wanted = true;

            for (int i = 0; i < 36; i++) {
                char c = home[i];

                stick.wanted[i] = (c >= 'a' && c <= 'z') ? (char)(c - 'a' + 'A') : c;
            }

            stick.wanted[36] = '\0';
        }
    }

    /* The further doors init made: each a word nobody else knows, never the
     * 0 an ordinary request may carry, and a thread to stamp it. */
    main_door = endpoint;
    doors[0].ep = keyring_ep;
    doors[1].ep = maps_cache_ep;
    doors[2].ep = models_ep;

    for (size_t d = 0; d < DOORS; d++) {
        if (doors[d].ep < 0) {
            continue;
        }

        while (doors[d].token == 0
               && kosmos_entropy(&doors[d].token, sizeof doors[d].token)
                  == (long)sizeof doors[d].token) {
        }

        /* Open with its word, or shut and saying so: either way a thread
         * receives on it, so nobody who asks through it waits for good. */
        doors[d].open = doors[d].token != 0;

        if (!doors[d].open) {
            say(console, "diskfs: no entropy for a door; it is shut, and refuses what is asked of it\n");
        }

        if (kosmos_thread_start(door_main, (unsigned long)d) < 0) {
            doors[d].open = false;
            say(console, "diskfs: a door's thread would not start; whoever asks through it will wait\n");
        }
    }

    diskcache_init(&A->cache, &dev, DISKCACHE_MOST, 4);
    kfs_init(&A->kfs, &(struct kfs_disk){ 0 });
    A->kfs.disk = diskcache_disk(&A->cache);
    A->kfs.zeros = A->zeros;
    A->kfs.zero_blocks = STICK_MOST / KFS_BLOCK;

    {
        struct sysinfo info;
        struct schedinfo sched;

        if (kosmos_sysinfo(&info) == 0 && info.counter_hz != 0) {
            counter_hz = info.counter_hz;
        }

        if (kosmos_sched_info(&sched) == 0 && sched.tick_hz != 0) {
            tick_hz = sched.tick_hz;
        }
    }

    for (;;) {
        static struct message msg;
        uint64_t sender = 0;
        unsigned long wait = group_wait();
        long got = kosmos_receive(endpoint, &msg, &sender, 0, wait);

        /*
         * Nobody asked by the time the open group was due: committed. A
         * receive that timed out says `IPC_NO_MESSAGE` (-7), not what
         * `kosmos.h` names (`smbfs.c` stopped serving over the difference),
         * so with a deadline set anything but a message is the deadline.
         */
        if (got != 0 && wait != 0) {
            (void)group_commit();
            continue;
        }

        if (got != 0) {
            return;
        }

        answer(&msg, sender);

        /* A group older than its second, under requests that never stop. */
        if (A->kfs.open && group_wait() == 1
            && kosmos_ticks() >= group_began + counter_hz * GROUP_MS / 1000u) {
            (void)group_commit();
        }
    }
}

void diskfs_server(long endpoint, long read_ep, long write_ep, long disks_read_ep,
                   long disks_write_ep, long devices_ep,
                   long console_ep, long keyring_ep, long maps_cache_ep, long models_ep)
{
    serve(endpoint, read_ep, write_ep, disks_read_ep, disks_write_ep, devices_ep,
          console_ep, keyring_ep, maps_cache_ep, models_ep);
}

/* `/Sandboxes`: the same server on the partition `opt/kosmos/sandboxes`
 * names, with no further doors - nothing but the Sandboxes reach in. */
void sandboxfs_server(long endpoint, long read_ep, long write_ep, long disks_read_ep,
                      long disks_write_ep, long devices_ep, long console_ep)
{
    drive.option = "opt/kosmos/sandboxes";
    drive.root = "Sandboxes";
    drive.layout = SANDBOXES_LAYOUT;
    drive.called = "/Sandboxes";
    drive.tag = "sandboxes: ";
    drive.named = true;
    serve(endpoint, read_ep, write_ep, disks_read_ep, disks_write_ep, devices_ep,
          console_ep, -1, -1, -1);
}

/* `/Models`: the same again on the partition `opt/kosmos/models` names -
 * the language models, which the LLM server alone is handed. */
void modelsfs_server(long endpoint, long read_ep, long write_ep, long disks_read_ep,
                     long disks_write_ep, long devices_ep, long console_ep)
{
    drive.option = "opt/kosmos/models";
    drive.root = "Models";
    drive.layout = MODELS_LAYOUT;
    drive.called = "/Models";
    drive.tag = "models: ";
    drive.named = true;
    serve(endpoint, read_ep, write_ep, disks_read_ep, disks_write_ep, devices_ep,
          console_ep, -1, -1, -1);
}
