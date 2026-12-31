/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The keyring: the passwords Kosmos keeps, sealed on the disk, and the
 * doors that decide who may ask what (`docs/keyring.md`, step K4).
 *
 * **Doors, never names.** Two endpoints, each handed to one process:
 *
 *   - **`smb`**, to smbfs: list, get, put and forget entries of kind SMB,
 *     and no other kind;
 *   - **`manage`**, to Passwords and the `keyring` program: every entry
 *     without its secret, forget, edit, the keyring's state - and `REVEAL`,
 *     the one operation that hands a secret to anybody but smbfs, for the
 *     Show button (Diego's decision 5).
 *
 * The kernel has no wait on two endpoints, so the main thread receives on
 * `smb` and a thread receives on `manage` and calls `smb` with the request
 * stamped, in the message's `tag`, by a word from the kernel's entropy that
 * nobody outside this process knows - `diskfs.c`'s second door and `smbfs.c`'s
 * waiters, the same shape. One thread holds every entry.
 *
 * **The file** is `keyfile.c`'s, sealed whole with AES-256-CCM, at
 * `/Keyring/keyring`, and the key is `/Keyring/machine-key` - 32 bytes from
 * the kernel's entropy, made the first time (decision 3: on the disk). Both
 * are reached through the disk server's second door, which reaches
 * `/Keyring` and nothing else, and which no program holds (K3).
 *
 * **Every change is written before it is answered**, and undone in memory
 * when the write fails, so what a caller is told is what is on the disk.
 * **A file that does not open is never overwritten**: it is renamed
 * `keyring.unopened-<date>`, an empty keyring begins, and the log says so
 * (*When the file does not open*).
 *
 * **Secrets are zeroed** wherever they passed: the request and the reply
 * once answered, the region a file was sealed or opened in, and an entry
 * forgotten.
 *
 * **The lock** (`docs/login.md`, L2; keyring.md's K9). On a machine with a
 * login password the file key is not on the disk: it is sealed under the
 * password, through Argon2id, in `/Keyring/lock` (`keyfile.h`), and the
 * keyring starts **sealed** - every door answers `KEY_ERR_LOCKED`, and a
 * GET that asked to wait is held - until the window manager hands it the
 * password through the `lock` door. Two more doors, then:
 *
 *   - **`lock`**, the window manager's: the state, UNLOCK, SET, CHANGE,
 *     REMOVE, FORGOT and MEASURE (`lockproto.h`);
 *   - **`login`**, `telnetd`'s and `vncd`'s: CHECK, which says yes or no and
 *     opens nothing.
 *
 * **The hash runs on a worker thread**, so this thread goes on answering
 * every door while it does: a request is answered "taken", the worker is
 * handed the job, and when it is done it calls this thread's own endpoint
 * with a word of its own - the doors' shape - so that one thread still
 * holds every entry, the key, and the lock. Then the window manager is
 * pulsed; a CHECK, whose caller is a connection, was held and is answered.
 *
 * **Every step that changes where the key is survives a power cut**, and
 * the keyring file's header is the step that decides: its key place says 2
 * once a password is set, and 0 once one is removed. Setting: the lock
 * written, then the keyring's place 2, then the machine key zeroed and
 * removed. Removing: the machine key written, then the place 0, then the
 * lock removed. A boot that finds both the lock and the machine key does
 * what the place says - a password (and the machine key goes after the next
 * right one, once the lock is known to open), or none (and the lock goes).
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "kosmos.h"
#include "diskproto.h"
#include "diskask.h"
#include "keyproto.h"
#include "lockproto.h"
#include "sshkeyproto.h"
#include "peopleproto.h"

#include "../init/say.h"
#include "../kits/crypto/argon2.h"
#include "crypto.h"
#include "clock_epoch.h"
#include "keyfile.h"

void keyring_server(long smb_door, long manage_door, long disk, long devices,
                    long console, long mail_door, long sharing_door, long vpn_door,
                    long lock_door, long login_door, long ssh_door,
                    long bluetooth_door, long sshclient_door, long irc_door,
                    long wifi_door, long firewall_door, long models_door);

static long firewall = -1;          /* `/Network/Firewall`, told of wrong passwords */

static const char KEY_PATH[] = "/Keyring/machine-key";
static const char FILE_PATH[] = "/Keyring/keyring";
static const char LOCK_PATH[] = "/Keyring/lock";
static const char TRIES_PATH[] = "/Keyring/lock.tries";
static const char PEOPLE_PATH[] = "/Keyring/people";

/* The lock's Argon2id (`docs/login.md`, *The parameters*): 64 MiB, one
 * lane, and as many passes as a quarter of a second buys on this machine,
 * two at the least. */
#define LOCK_MEMORY_KIB  65536u
#define LOCK_LANES           1u
#define LOCK_PASSES_LEAST    2u
#define LOCK_TARGET_PARTS    4u     /* a quarter of a second: the counter's rate / 4 */

/* Wrong tries before a wait (D10): three at the keyboard and from one
 * address; more from the network as a whole, which is everybody on it, so
 * that the owner's own tries from another machine are not spent by a
 * stranger's. */
#define KEYBOARD_FREE  3u
#define ADDRESS_FREE   3u
#define NETWORK_FREE  10u

/*
 * The addresses whose tries are counted one by one: a fixed table, on
 * purpose - an attacker who can choose its address must not be able to
 * make the keyring hold one entry per address it invents. Past it the
 * oldest is forgotten, and the network's own count, which no address can
 * leave, still holds.
 */
#define ADDRESSES     64u

/* How many entries a file may hold: CCM with a 12-byte nonce counts its
 * plaintext in three bytes, so sixteen megabytes - about twenty thousand -
 * and the format, not a number chosen here, is the ceiling. */
#define RECORDS_MOST  ((16u * 1024u * 1024u - KEYFILE_COUNTS_BYTES) / sizeof(struct key_record))

static long console = -1;
static long devices = -1;
static long smb = -1;

static uint8_t key[KEYFILE_KEY_BYTES];
static bool have_key;
static uint32_t file_state = KEY_FILE_NEW;
static bool disk_ok;

static struct key_record *records;
static size_t count, room;
static uint32_t next_id = 1;

/* Where the key is, as the keyring file's header says it (KEYFILE_PLACE_*). */
static uint32_t key_place = KEYFILE_PLACE_FILE;

/* The lock: how the machine stands, and the lock file as it is on the disk. */
static uint32_t lock_state = LOCK_NONE;
static bool lock_present;
static struct lockfile lock;

/*
 * **The people of this machine** (`peopleproto.h`, `docs/login.md` D16):
 * one, today, given on the first-password sheet. Read at start; while there
 * is one, the lock asks a name with the password and UNLOCK checks it.
 */
static struct person person;
static bool have_person;
static uint8_t lock_file[LOCKFILE_MOST];
static size_t lock_size;
static bool key_on_disk_too;    /* a password, and the machine key still beside it */
static bool forgot_boot;        /* this boot's line says opt/kosmos/lock=forgot */
static uint64_t hz = 62500000u; /* the counter's rate, from sysinfo */

/* What the last check at the keyboard said, how many have finished, and
 * the last MEASURE. */
static uint32_t verdict = LOCK_VERDICT_NONE;
static uint32_t checks;
static uint32_t check_ms;

/* A count of wrong tries in a row; `until` is when the next may be had,
 * in counter ticks - the wait is measured, so it is the counter's
 * (`CLAUDE.md`, *Two clocks*) - and `last_unix` is the date of the last,
 * which is what survives a restart. */
struct count {
    uint32_t tries;
    uint64_t last_unix;
    uint64_t until;
};

static struct count keyboard, network;

static struct address {
    uint32_t     ipv4;
    bool         used;
    uint64_t     seen;
    struct count c;
} addresses[ADDRESSES];

/*
 * **The worker's job**: one at a time, handed over through `job_posted` -
 * 1 while the worker has it - and handed back by a call to this thread's
 * endpoint stamped with `worker_token`. While the worker has it this
 * thread does not touch it; `busy` is this thread's own memory of that.
 */
struct job {
    uint32_t op;                /* the LOCK_OP_* that asked */
    bool     verify;            /* `secret` against the lock: `right`, and `file_key` */
    bool     make;              /* a key from `fresh` with `made`'s parameters: `derived` */
    bool     measure;           /* only what a check with `check` costs: `took` */
    uint8_t  secret[LOCK_SECRET_MAX];
    uint32_t secret_bytes;
    uint8_t  fresh[LOCK_SECRET_MAX];
    uint32_t fresh_bytes;
    struct lockfile check;      /* the lock's parameters, to verify with */
    uint8_t  lock_file[LOCKFILE_MOST];
    size_t   lock_bytes;
    struct lockfile made;       /* the new lock's; `passes` 0 is measured first */
    uint64_t sender;            /* CHECK's caller, held */
    uint32_t from_ipv4;
    bool     name_wrong;        /* UNLOCK, CHECK: not this machine's person; answered as wrong */
    bool     with_person;       /* SET, FORGOT: `person` is the first person to keep */
    bool     at_boot;           /* AT_BOOT: on or off (D18) */
    struct person person;

    /* What the worker says. */
    bool     failed;            /* the hash could not be run: no memory */
    bool     right;
    uint8_t  file_key[KEYFILE_KEY_BYTES];
    uint8_t  derived[KEYFILE_KEY_BYTES];
    uint64_t took;              /* counter ticks of the last hash */
};

static struct job job;
static volatile uint32_t job_posted;
static bool busy;
static uint64_t worker_token;

/*
 * **A token a door thread stamps what it forwards with**, so the main
 * thread knows a message came from its own thread and not from a holder of
 * its endpoint. Drawn from the entropy source; on a machine that has none -
 * no RDRAND and no virtio-rng - made from the counter instead, and said.
 * That is weaker, and only a server already holding the keyring's main
 * endpoint could use it; a keyring whose doors never open is worse, since
 * everybody who calls one waits for ever, the window manager first
 * (`testing.md` 18.1069).
 */
static void tell(const char *a, unsigned long n, bool with_n, const char *b);

static void make_token(uint64_t *t, unsigned which)
{
    static bool said;

    if (kosmos_entropy(t, sizeof *t) == (long)sizeof *t && *t != 0) {
        return;
    }

    *t = (kosmos_ticks() * 0x9e3779b97f4a7c15ull) ^ ((uint64_t)(which + 1) << 56) ^ (uint64_t)t;
    if (*t == 0) {
        *t = 1;
    }

    if (!said) {
        said = true;
        tell("no entropy on this machine; the doors' tokens come from the "
             "counter", 0,
             false, NULL);
    }
}
static bool worker_open;

/* The endpoint the window manager handed with its last `lock` request, to
 * pulse when a hash is done: set by the `lock` door's thread, read here. */
static long notify = -1;
static kosmos_lock_t notify_lock = KOSMOS_LOCK_INIT;

/* GETs held while the keyring is sealed, answered when it opens. */
struct held {
    uint64_t sender;
    uint16_t own;
    char     service[KEY_SERVICE_MAX];
    char     account[KEY_ACCOUNT_MAX];
};

static struct held *held;
static size_t held_count, held_room;

/*
 * **The doors after the first**, each forwarding to the first with a word of
 * its own stamped on: `manage`, Passwords', which sees every kind;
 * `mail` (`docs/mail.md` M0, 8 October), Mail's, which is `smb`'s twin for
 * mail's kind - keep, read and forget its own entries and see nothing else;
 * `sharing` (`docs/sharing.md` N12c), smbd's, the same for the account
 * a visitor signs in to this machine with; and `vpn` (`docs/vpn.md` V4),
 * wgd's, the same for a WireGuard interface's private key; and the lock's
 * two, `lock` and `login` (`lockproto.h`), which speak a shape of their own;
 * and `ssh` (`sshkeyproto.h`, `docs/ssh.md` S3), sshd's: the host key and
 * the keys let in; and `sshclient` (`docs/sshclient.md` T4), Remote
 * Terminal's: the passwords it keeps, `KEY_KIND_SSH`, as `mail` keeps
 * Mail's, and this computer's own key signing for it (`SSHID_*`); and `irc`
 * (`docs/irc.md` C2), Chat's: the passwords its accounts sign in with by
 * SASL, `KEY_KIND_IRC`, `mail`'s twin for that kind; and `wifi`
 * (`docs/wifi.md` W9a), the Network window's and the Deskbar's: the
 * networks remembered, `KEY_KIND_WIFI`, service the network's name and
 * account its security - an open network's entry kept with no secret; and
 * `models` (`docs/xavierclient.md` L3), Xavier's: API keys of model
 * services, `KEY_KIND_MODEL`. The
 * first endpoint is `smb`'s, untagged.
 */
enum { DOOR_KEYS, DOOR_LOCK, DOOR_LOGIN, DOOR_SSH, DOOR_SSHCLIENT };

struct door {
    const char *name;
    long        ep;
    uint64_t    token;
    bool        open;
    uint16_t    kind;           /* the kind it keeps; 0 for manage, which sees all */
    int         role;           /* DOOR_KEYS, or the lock's two (`lockproto.h`) */
};

static struct door doors[] = {
    { "manage",  -1, 0, false, 0, DOOR_KEYS },
    { "mail",    -1, 0, false, KEY_KIND_MAIL, DOOR_KEYS },
    { "sharing", -1, 0, false, KEY_KIND_SHARING, DOOR_KEYS },
    { "vpn",     -1, 0, false, KEY_KIND_VPN, DOOR_KEYS },
    { "lock",    -1, 0, false, 0, DOOR_LOCK },
    { "login",   -1, 0, false, 0, DOOR_LOGIN },
    { "ssh",     -1, 0, false, 0, DOOR_SSH },
    { "bluetooth", -1, 0, false, KEY_KIND_BLUETOOTH, DOOR_KEYS },
    { "sshclient", -1, 0, false, KEY_KIND_SSH, DOOR_SSHCLIENT },
    { "irc",     -1, 0, false, KEY_KIND_IRC, DOOR_KEYS },
    { "wifi",    -1, 0, false, KEY_KIND_WIFI, DOOR_KEYS },
    { "models",  -1, 0, false, KEY_KIND_MODEL, DOOR_KEYS },
};

#define DOORS (sizeof doors / sizeof doors[0])

/*
 * ------------------------------------------------------------------------
 * Saying things.
 * ------------------------------------------------------------------------
 */

static void tell(const char *a, unsigned long n, bool with_n, const char *b)
{
    struct say_line line;

    say_begin(&line);
    say_text(&line, "keyring: ");
    say_text(&line, a);
    if (with_n) {
        say_dec(&line, n);
    }
    if (b != NULL) {
        say_text(&line, b);
    }
    say_send(console, &line);
}

static void put_text(char *field, size_t size, const char *text)
{
    size_t n = strlen(text);

    if (n >= size) {
        n = size - 1;
    }

    memcpy(field, text, n);
    field[n] = '\0';
}

static uint64_t now(void)
{
    return clock_epoch(devices);
}

/*
 * ------------------------------------------------------------------------
 * The disk, through its second door: `diskproto.h` as a client.
 * ------------------------------------------------------------------------
 */

static struct diskask disk = { .ep = -1 };

/* A region of `bytes`, mapped: its capability and where it is. */
struct region {
    long cap;
    uint8_t *at;
    unsigned long pages;
};

static bool region_make(struct region *r, size_t bytes)
{
    long at;

    r->pages = (bytes + 4095u) / 4096u;
    if (r->pages == 0) {
        r->pages = 1;
    }

    r->cap = kosmos_mem_create(r->pages);
    if (r->cap < 0) {
        return false;
    }

    at = kosmos_mem_map(r->cap);
    if (at < 0) {
        kosmos_cap_drop(r->cap);
        return false;
    }

    r->at = (uint8_t *)(uintptr_t)at;
    return true;
}

/* Zeroed before it goes: it held a sealed file or an opened one. */
static void region_free(struct region *r)
{
    memset(r->at, 0, r->pages * 4096u);
    kosmos_share_unmap((unsigned long)(uintptr_t)r->at, r->pages);
    kosmos_cap_drop(r->cap);
}

/* A file's size, or -1 when there is none. */
static long file_size(const char *path)
{
    if (diskask(&disk, DISK_OP_GETATTR, path, 0, 0, 0, -1, NULL, 0) != 0
        || diskask_said(&disk)->node.kind != DISK_KIND_FILE) {
        return -1;
    }

    return (long)diskask_said(&disk)->node.size;
}

/* A whole file into a region made for it: one read, which `diskfs.c`
 * answers with all of it or an error. */
static bool file_read(const char *path, struct region *r, size_t *bytes)
{
    long size = file_size(path);

    if (size < 0 || !region_make(r, (size_t)size)) {
        return false;
    }

    if (diskask(&disk, DISK_OP_READ, path, DISK_REGION, 0, (uint64_t)size, r->cap, NULL, 0) != 0
        || diskask_said(&disk)->bytes != (uint64_t)size) {
        region_free(r);
        return false;
    }

    *bytes = (size_t)size;
    return true;
}

/*
 * ------------------------------------------------------------------------
 * The key, and the file.
 * ------------------------------------------------------------------------
 */

static void set_aside(const char *path, const char *why)
{
    char to[64];
    struct say_line line;
    const char *name = strrchr(path, '/') + 1;
    uint64_t when = now();
    size_t n;

    put_text(to, sizeof to, name);
    n = strlen(to);
    put_text(to + n, sizeof to - n, ".unopened-");
    n = strlen(to);

    /* The date, or the counter when there is no clock: a name nothing else has. */
    {
        char digits[24];
        int d = 0;
        uint64_t v = when ? when : kosmos_ticks();

        do {
            digits[d++] = (char)('0' + v % 10);
            v /= 10;
        } while (v > 0 && d < (int)sizeof digits);

        while (d > 0 && n + 1 < sizeof to) {
            to[n++] = digits[--d];
        }
        to[n] = '\0';
    }

    if (diskask(&disk, DISK_OP_RENAME, path, 0, 0, 0, -1, to, (uint32_t)strlen(to)) == 0) {
        say_begin(&line);
        say_text(&line, "keyring: ");
        say_text(&line, path);
        say_text(&line, " ");
        say_text(&line, why);
        say_text(&line, "; moved to /Keyring/");
        say_text(&line, to);
        say_text(&line, ", and started an empty one - you can still try the old "
                        "one later");
        say_send(console, &line);
    } else {
        tell(why, 0, false, "; and couldn't move it aside, so the keyring won't "
                            "save anything");
        disk_ok = false;
    }
}

static bool make_key(void)
{
    if (kosmos_entropy(key, sizeof key) != (long)sizeof key) {
        tell("no entropy for a key", 0, false, NULL);
        return false;
    }

    if (diskask(&disk, DISK_OP_WRITE, KEY_PATH, 0, 0, 0, -1, key, sizeof key) != 0) {
        memset(key, 0, sizeof key);
        tell("couldn't write the key", 0, false, NULL);
        return false;
    }

    tell("made a key for this machine, at ", 0, false, KEY_PATH);
    return true;
}

static bool load_key(void)
{
    long size = file_size(KEY_PATH);

    if (size < 0) {
        return make_key();
    }

    if (size != (long)sizeof key
        || diskask(&disk, DISK_OP_READ, KEY_PATH, 0, 0, sizeof key, -1, NULL, 0) != 0
        || diskask_said(&disk)->length != sizeof key) {
        /* A key that is not one: kept, and another made, so the file it
         * sealed will be kept aside too rather than overwritten. */
        set_aside(KEY_PATH, "is not a key");
        return make_key();
    }

    memcpy(key, diskask_said(&disk)->u.data, sizeof key);
    memset(disk.rep.data, 0, sizeof disk.rep.data);
    return true;
}

static bool grow(size_t want)
{
    struct key_record *more;
    size_t to = room ? room : 16;

    if (want <= room) {
        return true;
    }

    if (want > RECORDS_MOST) {
        return false;
    }

    while (to < want) {
        to *= 2;
    }

    if (to > RECORDS_MOST) {
        to = RECORDS_MOST;
    }

    more = realloc(records, to * sizeof *more);
    if (more == NULL) {
        return false;
    }

    memset(more + room, 0, (to - room) * sizeof *more);
    records = more;
    room = to;
    return true;
}

/* Every entry, sealed, written whole: the disk's journal makes the old file
 * or the new one, never half of each. */
static bool save(void)
{
    struct region r;
    uint8_t nonce[KEYFILE_NONCE_BYTES];
    size_t bytes = keyfile_bytes_for(records, count);
    long sealed;
    uint32_t e;

    if (!disk_ok || !have_key) {
        return false;
    }

    if (kosmos_entropy(nonce, sizeof nonce) != (long)sizeof nonce
        || !region_make(&r, bytes)) {
        return false;
    }

    sealed = keyfile_seal_at(key, nonce, records, count, next_id, key_place, r.at,
                             r.pages * 4096u);
    e = sealed < 0 ? DISK_ERR_NO_DISK
                   : diskask(&disk, DISK_OP_WRITE, FILE_PATH, DISK_REGION, 0, (uint64_t)sealed, r.cap, NULL, 0);
    region_free(&r);
    return e == 0;
}

static void open_file(void)
{
    struct region r;
    size_t bytes;
    long holds;
    int answer;

    if (file_size(FILE_PATH) < 0) {
        file_state = KEY_FILE_NEW;
        if (!save()) {
            tell("couldn't write an empty keyring", 0, false, NULL);
        }
        return;
    }

    if (!file_read(FILE_PATH, &r, &bytes)) {
        tell("couldn't read the keyring; left it unchanged", 0, false, NULL);
        disk_ok = false;
        return;
    }

    holds = keyfile_holds(r.at, bytes);
    if (holds < 0 || !grow((size_t)holds)) {
        region_free(&r);
        set_aside(FILE_PATH, "is not a keyring Kosmos can read");
        file_state = KEY_FILE_SET_ASIDE;
        (void)save();
        return;
    }

    answer = keyfile_open(key, r.at, bytes, records, room, &count, &next_id);
    region_free(&r);

    if (answer == KEYFILE_OK) {
        file_state = KEY_FILE_OPENED;
        tell("opened, ", count, true, count == 1 ? " entry" : " entries");
        return;
    }

    set_aside(FILE_PATH, answer == KEYFILE_OTHER_KEY ? "needs another key"
                       : answer == KEYFILE_ALTERED  ? "doesn't open with this "
                                                      "machine's key"
                       : "is not a keyring Kosmos can read");
    file_state = KEY_FILE_SET_ASIDE;
    count = 0;
    next_id = 1;
    (void)save();
}

/*
 * **Trying a set-aside keyring again** (`docs/keyring.md`, *When the file
 * does not open*: "nothing is lost by trying again later"). Nothing did,
 * until 11 October 2026: the reader refused a kind it was not told of, the
 * M700's keyring - its share, mail and sharing passwords - was set aside,
 * and an empty one begun. So a keyring that opens *empty* looks at what
 * was set aside, newest first, and takes back the first that now opens with
 * this machine's key and holds anything. An empty keyring has nothing to
 * lose; the set-aside file stays where it is.
 */
static void take_back(void)
{
    char best[DISK_PATH_MAX] = "";
    char tried[DISK_PATH_MAX] = "";
    uint64_t offset = 0;

    if (!disk_ok || !have_key || count != 0) {
        return;
    }

    for (;;) {
        /* The newest name not yet tried: the names end in a date, so the
         * greatest of equal length is the latest. */
        best[0] = '\0';
        offset = 0;

        for (;;) {
            const struct disk_reply *rp;
            uint32_t used = 0;

            if (diskask(&disk, DISK_OP_LIST, "/Keyring", 0, offset, 0, -1, NULL, 0) != 0) {
                return;
            }

            rp = diskask_said(&disk);

            while (used < rp->length) {
                const char *name = rp->u.data + used;
                const char *end = memchr(name, '\0', rp->length - used);
                size_t len = end != NULL ? (size_t)(end - name) : rp->length - used;

                if (strncmp(name, "keyring.unopened-", 17) == 0 && len < 64
                    && (tried[0] == '\0' || strlen(name) < strlen(tried)
                        || (strlen(name) == strlen(tried) && strcmp(name, tried) < 0))
                    && (best[0] == '\0' || strlen(name) > strlen(best)
                        || (strlen(name) == strlen(best) && strcmp(name, best) > 0))) {
                    put_text(best, sizeof best, name);
                }

                used += (uint32_t)len + 1;
            }

            if (!rp->more) {
                break;
            }

            offset = rp->offset;
        }

        if (best[0] == '\0') {
            return;
        }

        put_text(tried, sizeof tried, best);

        {
            char path[DISK_PATH_MAX];
            struct region r;
            size_t bytes;
            long holds;
            size_t got = 0;
            uint32_t next = 1;

            put_text(path, sizeof path, "/Keyring/");
            put_text(path + 9, sizeof path - 9, best);

            if (!file_read(path, &r, &bytes)) {
                continue;
            }

            holds = keyfile_holds(r.at, bytes);

            if (holds > 0 && grow((size_t)holds)
                && keyfile_open(key, r.at, bytes, records, room, &got, &next) == KEYFILE_OK
                && got > 0) {
                region_free(&r);
                count = got;
                next_id = next;

                if (save()) {
                    file_state = KEY_FILE_OPENED;
                    tell("restored the keyring from /Keyring/", 0, false, best);
                    tell("it holds ", count, true, count == 1 ? " entry" : " entries");
                } else {
                    count = 0;
                    next_id = 1;
                }
                return;
            }

            region_free(&r);
            count = 0;
            next_id = 1;
        }
    }
}

/*
 * ------------------------------------------------------------------------
 * The operations.
 * ------------------------------------------------------------------------
 */

static bool ended(const char *s, size_t room_bytes)
{
    return memchr(s, 0, room_bytes) != NULL;
}

static bool request_well_formed(const struct key_request *rq)
{
    const struct key_entry *e = &rq->entry;

    return ended(e->used_by_name, sizeof e->used_by_name)
        && ended(e->service, sizeof e->service)
        && ended(e->account, sizeof e->account)
        && ended(e->title, sizeof e->title)
        && ended(e->notes, sizeof e->notes)
        && ended(e->shares, sizeof e->shares);
}

static struct key_record *by_id(uint32_t id)
{
    for (size_t i = 0; i < count; i++) {
        if (records[i].entry.id == id) {
            return &records[i];
        }
    }

    return NULL;
}

static struct key_record *by_name(uint16_t kind, const char *service, const char *account)
{
    for (size_t i = 0; i < count; i++) {
        if (records[i].entry.kind == kind
            && strcmp(records[i].entry.service, service) == 0
            && strcmp(records[i].entry.account, account) == 0) {
            return &records[i];
        }
    }

    return NULL;
}

/* What a door sees: `manage` every kind, the others their own. */
static bool sees(bool managing, uint16_t own, uint16_t kind)
{
    return managing || kind == own;
}

static void op_list(const struct key_request *rq, struct key_reply *rp, bool managing,
                    uint16_t own)
{
    const struct key_record *best = NULL;

    for (size_t i = 0; i < count; i++) {
        const struct key_record *r = &records[i];

        if (r->entry.id > rq->entry.id && sees(managing, own, r->entry.kind)
            && (best == NULL || r->entry.id < best->entry.id)) {
            best = r;
        }
    }

    if (best == NULL) {
        rp->error = KEY_ERR_NONE;
        return;
    }

    rp->entry = best->entry;
    rp->count = (uint32_t)count;
}

/* A GET answered: who asked and when, dated on the entry. */
static void used(struct key_record *r)
{
    struct sender_info who;

    r->entry.used_unix = now();
    r->entry.uses++;
    if (kosmos_sender(&who) == 0) {
        r->entry.used_by = who.id;
        memcpy(r->entry.used_by_name, who.name, sizeof r->entry.used_by_name - 1);
        r->entry.used_by_name[sizeof r->entry.used_by_name - 1] = '\0';
    }
    (void)save();       /* a use not dated on the disk is not worth refusing for */
}

static void op_get(const struct key_request *rq, struct key_reply *rp, uint16_t own)
{
    struct key_record *r = by_name(own, rq->entry.service, rq->entry.account);

    if (r == NULL) {
        rp->error = KEY_ERR_NONE;
        return;
    }

    /* Kept long: not this shape's to carry, and never cut to fit it
     * (`keyproto.h`, *A long secret*). */
    if (r->secret_bytes > KEY_SECRET_MAX) {
        rp->entry = r->entry;
        rp->error = KEY_ERR_TOO_LONG;
        return;
    }

    used(r);

    rp->entry = r->entry;
    rp->secret_bytes = r->secret_bytes;
    memcpy(rp->secret, r->secret, r->secret_bytes);
}

/*
 * **A secret kept for (service, account)**, of the door's own kind: new, or
 * replacing the one there. Both shapes come here - `secret` is the
 * request's, `most` is what its shape may carry, and the record has room
 * for the longer. `shares` is the short shape's, NULL from the long one,
 * which has no such field and leaves the entry's as they are. KEY_ERR_* or
 * 0, and the record in `*out`.
 */
static uint32_t put_secret(uint16_t own, const char *service, const char *account,
                           const char *title, uint16_t flags, const char *shares,
                           const uint8_t *secret, uint32_t bytes, uint32_t most,
                           struct key_record **out)
{
    struct key_record *r;
    struct key_record was;
    bool fresh;

    if (bytes > most || most > sizeof r->secret) {
        return KEY_ERR_TOO_LONG;
    }

    if (service[0] == '\0' || account[0] == '\0') {
        return KEY_ERR_BAD_OP;
    }

    r = by_name(own, service, account);
    fresh = r == NULL;

    /* No secret: what is kept about an entry there is - its shares, its
     * title - and the password it has, kept (smbfs, a share connected on a
     * session signed into from the keyring, holds no password to send).
     * But for Wi-Fi: an open network joined is remembered too, with nothing
     * to keep but its name and its at-start flag (`docs/wifi.md` W9a). */
    if (fresh && bytes == 0 && own != KEY_KIND_WIFI) {
        return KEY_ERR_NONE;
    }

    if (fresh) {
        if (!grow(count + 1)) {
            return KEY_ERR_FULL;
        }

        r = &records[count++];
        memset(r, 0, sizeof *r);
        r->entry.id = next_id++;
        r->entry.kind = own;
        r->entry.created_unix = now();
        put_text(r->entry.service, sizeof r->entry.service, service);
        put_text(r->entry.account, sizeof r->entry.account, account);
    }

    was = *r;
    r->entry.modified_unix = now();
    r->entry.flags = flags & KEY_AT_START;
    if (title[0] != '\0') {
        put_text(r->entry.title, sizeof r->entry.title, title);
    }
    if (shares != NULL) {
        memcpy(r->entry.shares, shares, sizeof r->entry.shares);
        r->entry.shares[sizeof r->entry.shares - 1] = '\0';
        r->entry.shares[sizeof r->entry.shares - 2] = '\0';
    }
    if (bytes > 0) {
        memset(r->secret, 0, sizeof r->secret);
        memcpy(r->secret, secret, bytes);
        r->secret_bytes = bytes;
    }

    if (!save()) {
        if (fresh) {
            memset(r, 0, sizeof *r);
            count--;
            next_id--;
        } else {
            *r = was;
        }
        memset(&was, 0, sizeof was);
        return KEY_ERR_DISK;
    }

    memset(&was, 0, sizeof was);
    *out = r;
    return 0;
}

static void op_put(const struct key_request *rq, struct key_reply *rp, uint16_t own)
{
    struct key_record *r = NULL;

    rp->error = put_secret(own, rq->entry.service, rq->entry.account, rq->entry.title,
                           rq->entry.flags, rq->entry.shares, rq->secret, rq->secret_bytes,
                           KEY_SECRET_MAX, &r);
    if (rp->error == 0) {
        rp->entry = r->entry;
    }
}

static void op_forget(const struct key_request *rq, struct key_reply *rp, bool managing,
                      uint16_t own)
{
    struct key_record *r = by_id(rq->entry.id);
    struct key_record was;
    size_t at;

    if (r == NULL || !sees(managing, own, r->entry.kind)) {
        rp->error = KEY_ERR_NONE;
        return;
    }

    at = (size_t)(r - records);
    was = *r;
    memmove(r, r + 1, (count - at - 1) * sizeof *r);
    count--;
    memset(&records[count], 0, sizeof records[count]);

    if (!save()) {
        memmove(&records[at + 1], &records[at], (count - at) * sizeof *records);
        records[at] = was;
        count++;
        rp->error = KEY_ERR_DISK;
    }

    memset(&was, 0, sizeof was);
}

static void op_edit(const struct key_request *rq, struct key_reply *rp)
{
    struct key_record *r = by_id(rq->entry.id);
    struct key_entry was;

    if (r == NULL) {
        rp->error = KEY_ERR_NONE;
        return;
    }

    was = r->entry;
    put_text(r->entry.title, sizeof r->entry.title, rq->entry.title);
    put_text(r->entry.notes, sizeof r->entry.notes, rq->entry.notes);
    r->entry.flags = rq->entry.flags & KEY_AT_START;
    r->entry.modified_unix = now();

    if (!save()) {
        r->entry = was;
        rp->error = KEY_ERR_DISK;
        return;
    }

    rp->entry = r->entry;
}

static void op_reveal(const struct key_request *rq, struct key_reply *rp)
{
    struct key_record *r = by_id(rq->entry.id);

    if (r == NULL) {
        rp->error = KEY_ERR_NONE;
        return;
    }

    /* This computer's key signs and is never shown, not even to Passwords:
     * a seed on a screen is a key anyone looking can copy. */
    if (r->entry.kind == KEY_KIND_SSH_ID) {
        rp->entry = r->entry;
        rp->error = KEY_ERR_NOT_THIS_DOOR;
        return;
    }

    /* Kept long: Show asks again in the long shape. */
    if (r->secret_bytes > KEY_SECRET_MAX) {
        rp->entry = r->entry;
        rp->error = KEY_ERR_TOO_LONG;
        return;
    }

    rp->entry = r->entry;
    rp->secret_bytes = r->secret_bytes;
    memcpy(rp->secret, r->secret, r->secret_bytes);
}

/*
 * ------------------------------------------------------------------------
 * The lock (`docs/login.md`, L2): the files.
 * ------------------------------------------------------------------------
 */

static void delete_file(const char *path)
{
    (void)diskask(&disk, DISK_OP_DELETE, path, 0, 0, 0, -1, NULL, 0);
}

/* The keyring file's key place, read from its header: -1 when there is no
 * file or it is not one this reads, which `open_file` then says. */
static long keyring_place(void)
{
    struct region r;
    size_t bytes;
    long place;

    if (file_size(FILE_PATH) < 0 || !file_read(FILE_PATH, &r, &bytes)) {
        return -1;
    }

    place = keyfile_place(r.at, bytes);
    region_free(&r);
    return place;
}

/* The lock file into `lock_file` and `lock`: 1 when it is one, 0 when there
 * is none, -1 when there is a file that is not. */
static int read_lock(void)
{
    long size = file_size(LOCK_PATH);
    const struct disk_reply *rp;

    lock_present = false;

    if (size < 0) {
        return 0;
    }

    if (size > (long)LOCKFILE_MOST
        || diskask(&disk, DISK_OP_READ, LOCK_PATH, 0, 0, (uint64_t)size, -1, NULL, 0) != 0
        || diskask_said(&disk)->length != (uint32_t)size) {
        return -1;
    }

    rp = diskask_said(&disk);
    memcpy(lock_file, rp->u.data, (size_t)size);
    memset(disk.rep.data, 0, sizeof disk.rep.data);
    lock_size = (size_t)size;

    if (lockfile_read(lock_file, lock_size, &lock) != KEYFILE_OK) {
        memset(lock_file, 0, sizeof lock_file);
        lock_size = 0;
        return -1;
    }

    lock_present = true;
    return 1;
}

/* `l` and the file key sealed under `derived`, written whole - the disk's
 * journal leaves the old lock or the new one - and kept as what to check
 * against. */
static bool write_lock(const struct lockfile *l, const uint8_t derived[KEYFILE_KEY_BYTES],
                       const uint8_t file_key[KEYFILE_KEY_BYTES])
{
    uint8_t nonce[KEYFILE_NONCE_BYTES], out[LOCKFILE_MOST];
    long bytes;

    if (kosmos_entropy(nonce, sizeof nonce) != (long)sizeof nonce) {
        return false;
    }

    bytes = lockfile_seal(l, derived, nonce, file_key, out, sizeof out);
    if (bytes < 0
        || diskask(&disk, DISK_OP_WRITE, LOCK_PATH, 0, 0, 0, -1, out, (uint32_t)bytes) != 0) {
        memset(out, 0, sizeof out);
        return false;
    }

    memcpy(lock_file, out, (size_t)bytes);
    lock_size = (size_t)bytes;
    lock = *l;
    lock_present = true;
    memset(out, 0, sizeof out);
    return true;
}

/*
 * The machine key overwritten with zeros, then removed. **What this cannot
 * promise**: the disk is journalled, so the blocks the key was first written
 * in may outlive both; it is the file that goes, not every copy a disk
 * kept (`docs/login.md`, *Not here*: full-disk encryption).
 */
static bool remove_machine_key(void)
{
    static const uint8_t zeros[KEYFILE_KEY_BYTES];

    if (file_size(KEY_PATH) < 0) {
        return true;
    }

    (void)diskask(&disk, DISK_OP_WRITE, KEY_PATH, 0, 0, 0, -1, zeros, sizeof zeros);
    return diskask(&disk, DISK_OP_DELETE, KEY_PATH, 0, 0, 0, -1, NULL, 0) == 0;
}

/*
 * ------------------------------------------------------------------------
 * Wrong tries.
 * ------------------------------------------------------------------------
 */

static uint32_t wait_left(const struct count *c)
{
    uint64_t t = kosmos_ticks();

    return c->until > t ? (uint32_t)((c->until - t + hz - 1u) / hz) : 0;
}

static void wrong(struct count *c, uint32_t free_tries)
{
    c->tries++;
    c->last_unix = now();
    c->until = kosmos_ticks() + (uint64_t)lock_wait_seconds(c->tries, free_tries) * hz;
}

static void right(struct count *c)
{
    memset(c, 0, sizeof *c);
}

/* A count read back at boot: the wait that was left, from the dates. With
 * no clock, or one that went back, the whole wait again, from now - a
 * wait is never shortened by not knowing the time. */
static void resume(struct count *c, uint32_t tries, uint64_t last_unix, uint32_t free_tries)
{
    uint64_t wait = lock_wait_seconds(tries, free_tries), t = now(), gone = 0;

    c->tries = tries;
    c->last_unix = last_unix;

    if (last_unix != 0 && t != 0 && t >= last_unix) {
        gone = t - last_unix;
    }

    c->until = gone >= wait ? 0 : kosmos_ticks() + (wait - gone) * hz;
}

static void save_tries(void)
{
    struct locktries t;
    uint8_t out[LOCKTRIES_BYTES];

    if (!disk_ok) {
        return;
    }

    t.keyboard = keyboard.tries;
    t.keyboard_unix = keyboard.last_unix;
    t.network = network.tries;
    t.network_unix = network.last_unix;
    locktries_put(&t, out);

    if (diskask(&disk, DISK_OP_WRITE, TRIES_PATH, 0, 0, 0, -1, out, sizeof out) != 0) {
        tell("couldn't save the number of wrong tries; the count lasts until "
             "shutdown",
             0, false, NULL);
    }
}

static void load_tries(void)
{
    struct locktries t;
    long size = file_size(TRIES_PATH);

    if (size != (long)LOCKTRIES_BYTES
        || diskask(&disk, DISK_OP_READ, TRIES_PATH, 0, 0, LOCKTRIES_BYTES, -1, NULL, 0) != 0
        || diskask_said(&disk)->length != LOCKTRIES_BYTES
        || locktries_get((const uint8_t *)diskask_said(&disk)->u.data, LOCKTRIES_BYTES, &t)
           != KEYFILE_OK) {
        return;
    }

    resume(&keyboard, t.keyboard, t.keyboard_unix, KEYBOARD_FREE);
    resume(&network, t.network, t.network_unix, NETWORK_FREE);
}

/* An address's count; `make` takes a place for one not yet seen, the
 * oldest when they are all taken. */
static struct address *address_for(uint32_t ipv4, bool make)
{
    static uint64_t clock_of_use;
    struct address *oldest = &addresses[0];

    for (size_t i = 0; i < ADDRESSES; i++) {
        if (addresses[i].used && addresses[i].ipv4 == ipv4) {
            addresses[i].seen = ++clock_of_use;
            return &addresses[i];
        }
        if (!addresses[i].used || (oldest->used && addresses[i].seen < oldest->seen)) {
            oldest = &addresses[i];
        }
    }

    if (!make) {
        return NULL;
    }

    memset(oldest, 0, sizeof *oldest);
    oldest->used = true;
    oldest->ipv4 = ipv4;
    oldest->seen = ++clock_of_use;
    return oldest;
}

/*
 * ------------------------------------------------------------------------
 * The worker: the hash, away from the thread that answers.
 * ------------------------------------------------------------------------
 */

/* Argon2id of `password` with `l`'s parameters, into `out`: 64 MiB mapped
 * for it and given back after (`docs/login.md`: "taken for the check and
 * given back"), zeroed by Argon2 before it goes. */
static bool derive(const struct lockfile *l, const uint8_t *password, size_t bytes,
                   uint8_t out[KEYFILE_KEY_BYTES], uint64_t *took)
{
    size_t memory = argon2_memory(l->memory_kib, l->lanes);
    unsigned long pages = (unsigned long)((memory + 4095u) / 4096u);
    struct argon2 a;
    uint64_t began;
    long at;
    int made;

    if (memory == 0) {
        return false;
    }

    at = kosmos_map(pages);
    if (at < 0) {
        return false;
    }

    memset(&a, 0, sizeof a);
    a.type = ARGON2_ID;
    a.passes = l->passes;
    a.memory_kib = l->memory_kib;
    a.lanes = l->lanes;
    a.password = password;
    a.password_bytes = bytes;
    a.salt = l->salt;
    a.salt_bytes = LOCKFILE_SALT_BYTES;

    began = kosmos_ticks();
    made = argon2_hash(&a, out, KEYFILE_KEY_BYTES, (void *)(uintptr_t)at, pages * 4096u);
    *took = kosmos_ticks() - began;

    (void)kosmos_unmap((unsigned long)at, pages);
    return made == 0;
}

/* As many passes as a quarter of a second buys, from what one took. */
static uint32_t passes_for(uint64_t one)
{
    uint64_t target = hz / LOCK_TARGET_PARTS, p;

    if (one == 0) {
        return LOCK_PASSES_LEAST;
    }

    p = (target + one / 2u) / one;
    if (p < LOCK_PASSES_LEAST) {
        p = LOCK_PASSES_LEAST;
    }
    if (p > (1u << 16)) {
        p = 1u << 16;
    }

    return (uint32_t)p;
}

static void work(struct job *j)
{
    uint8_t made[KEYFILE_KEY_BYTES];

    j->failed = false;
    j->right = false;

    if (j->measure) {
        static const char word[] = "a check, measured";

        j->failed = !derive(&j->check, (const uint8_t *)word, sizeof word - 1, made, &j->took);
        memset(made, 0, sizeof made);
        return;
    }

    if (j->verify) {
        if (!derive(&j->check, j->secret, j->secret_bytes, made, &j->took)) {
            j->failed = true;
        } else {
            j->right = lockfile_open(made, j->lock_file, j->lock_bytes, j->file_key)
                       == KEYFILE_OK;

            /* Not this machine's person: the same hash was run, and the
             * answer is the one a wrong password gets (D16). */
            if (j->name_wrong) {
                j->right = false;
                memset(j->file_key, 0, sizeof j->file_key);
            }
        }

        memset(made, 0, sizeof made);
        memset(j->secret, 0, sizeof j->secret);

        if (j->failed || !j->right) {
            memset(j->fresh, 0, sizeof j->fresh);
            return;
        }
    }

    if (j->make) {
        /* Measured on this machine the first time: one pass, timed, then
         * the passes a quarter of a second buys - and the real key. */
        if (j->made.passes == 0) {
            struct lockfile once = j->made;
            uint64_t took = 0;

            once.passes = 1;
            if (!derive(&once, j->fresh, j->fresh_bytes, j->derived, &took)) {
                j->failed = true;
            }
            j->made.passes = passes_for(took);
        }

        if (!j->failed && !derive(&j->made, j->fresh, j->fresh_bytes, j->derived, &j->took)) {
            j->failed = true;
        }

        j->right = !j->failed;
    }

    memset(j->fresh, 0, sizeof j->fresh);
}

static void worker_main(unsigned long unused)
{
    static struct message done, back;

    (void)unused;

    for (;;) {
        while (__atomic_load_n(&job_posted, __ATOMIC_ACQUIRE) == 0) {
            (void)kosmos_futex_wait(&job_posted, 0, 0);
        }

        work(&job);
        __atomic_store_n(&job_posted, 0, __ATOMIC_RELEASE);

        memset(&done, 0, sizeof done);
        done.tag = worker_token;
        (void)kosmos_call(smb, &done, &back);
    }
}

static void post(void)
{
    busy = true;
    verdict = job.op == LOCK_OP_CHECK || job.op == LOCK_OP_MEASURE ? verdict
                                                                   : LOCK_VERDICT_CHECKING;
    __atomic_store_n(&job_posted, 1, __ATOMIC_RELEASE);
    (void)kosmos_futex_wake(&job_posted, 1);
}

/* The window manager told a hash is done; an endpoint that has gone is
 * forgotten. */
static void pulse_done(void)
{
    kosmos_lock(&notify_lock);
    if (notify >= 0 && kosmos_pulse(notify, LOCK_PULSE_DONE, checks) == -1) {
        kosmos_cap_drop(notify);
        notify = -1;
    }
    kosmos_unlock(&notify_lock);
}

/*
 * ------------------------------------------------------------------------
 * Opening, and what a right password finishes.
 * ------------------------------------------------------------------------
 */

/* GETs held while sealed: kept, answered when the keyring opens. */
static bool hold(uint64_t sender, uint16_t own, const struct key_request *rq)
{
    if (held_count == held_room) {
        size_t to = held_room ? held_room * 2u : 4u;
        struct held *more = realloc(held, to * sizeof *more);

        if (more == NULL) {
            return false;
        }

        held = more;
        held_room = to;
    }

    held[held_count].sender = sender;
    held[held_count].own = own;
    put_text(held[held_count].service, sizeof held[held_count].service, rq->entry.service);
    put_text(held[held_count].account, sizeof held[held_count].account, rq->entry.account);
    held_count++;
    return true;
}

static void op_get(const struct key_request *rq, struct key_reply *rp, uint16_t own);

static void answer_held(void)
{
    static struct message out;
    static struct key_request rq;
    struct key_reply *rp = (struct key_reply *)out.data;

    for (size_t i = 0; i < held_count; i++) {
        memset(&out, 0, sizeof out);
        memset(&rq, 0, sizeof rq);
        out.length = sizeof *rp;
        rq.op = KEY_OP_GET;
        put_text(rq.entry.service, sizeof rq.entry.service, held[i].service);
        put_text(rq.entry.account, sizeof rq.entry.account, held[i].account);

        if (have_key) {
            op_get(&rq, rp, held[i].own);
        } else {
            rp->error = KEY_ERR_SEALED;
        }

        rp->file = file_state;
        rp->count = (uint32_t)count;
        (void)kosmos_reply(held[i].sender, &out);
        memset(out.data, 0, sizeof out.data);
    }

    held_count = 0;
}

/* A removal of the password that was committed - the keyring's place says
 * 0 - and not finished: the machine key back, and the lock gone. */
static bool finish_removal(void)
{
    if (diskask(&disk, DISK_OP_WRITE, KEY_PATH, 0, 0, 0, -1, key, sizeof key) != 0) {
        return false;
    }

    delete_file(LOCK_PATH);
    delete_file(TRIES_PATH);
    lock_present = false;
    memset(lock_file, 0, sizeof lock_file);
    lock_size = 0;
    lock_state = LOCK_NONE;
    key_on_disk_too = false;
    right(&keyboard);
    right(&network);
    return true;
}

/* The keyring opened with the key the password unsealed. */
static void open_with(const uint8_t file_key[KEYFILE_KEY_BYTES])
{
    memcpy(key, file_key, sizeof key);
    have_key = true;
    lock_state = LOCK_OPEN;
    open_file();
    take_back();
    tell("the password opened it: ", count, true, count == 1 ? " entry" : " entries");

    if (key_place == KEYFILE_PLACE_FILE && !finish_removal()) {
        tell("couldn't finish removing the password; will try again at the next", 0,
             false, " right password");
    }

    answer_held();
}

/* What a password typed at the keyboard says: counted, the keyring opened
 * if it was sealed, and the machine key removed if a power cut left it. */
static bool keyboard_says(struct job *j)
{
    if (j->failed) {
        verdict = LOCK_VERDICT_FAILED;
        return false;
    }

    if (!j->right) {
        wrong(&keyboard, KEYBOARD_FREE);
        save_tries();
        verdict = LOCK_VERDICT_WRONG;
        return false;
    }

    right(&keyboard);
    save_tries();

    if (lock_state == LOCK_SEALED) {
        open_with(j->file_key);
    } else if (memcmp(j->file_key, key, sizeof key) != 0) {
        tell("the lock's key doesn't match the open keyring; nothing changed", 0,
             false, NULL);
        verdict = LOCK_VERDICT_FAILED;
        return false;
    }

    if (key_on_disk_too && lock_state == LOCK_OPEN && remove_machine_key()) {
        key_on_disk_too = false;
        tell("removed the machine key that the last change left on the disk", 0, false, NULL);
    }

    return true;
}

static bool write_people(const struct person *p);

static void finish_set(struct job *j, bool forgot)
{
    if (j->failed) {
        verdict = LOCK_VERDICT_FAILED;
        return;
    }

    /* Forgotten: the keyring and its lock kept aside, never deleted, and a
     * new key for an empty keyring (`docs/login.md`, *Forgetting it*). */
    if (forgot) {
        if (file_size(FILE_PATH) >= 0) {
            set_aside(FILE_PATH, "needs a password its owner forgot");
        }
        set_aside(LOCK_PATH, "is the lock of the keyring moved with it");
        lock_present = false;

        if (!disk_ok || kosmos_entropy(key, sizeof key) != (long)sizeof key) {
            memset(key, 0, sizeof key);
            verdict = LOCK_VERDICT_FAILED;
            return;
        }

        if (records != NULL) {
            memset(records, 0, room * sizeof *records);
        }
        count = 0;
        next_id = 1;
        file_state = KEY_FILE_NEW;
        have_key = true;            /* what `save` seals with, below */
    }

    if (!write_lock(&j->made, j->derived, key)) {
        if (forgot) {
            memset(key, 0, sizeof key);
            have_key = false;
        }
        verdict = LOCK_VERDICT_FAILED;
        return;
    }

    /* The step that decides: from here, the keyring says it is sealed
     * under a password. */
    key_place = KEYFILE_PLACE_PASSWORD;
    if (!save()) {
        if (forgot) {
            /* The new lock stays: it opens with the new password, and an
             * empty keyring is begun then. */
            memset(key, 0, sizeof key);
            have_key = false;
        } else {
            key_place = KEYFILE_PLACE_FILE;
            delete_file(LOCK_PATH);
            lock_present = false;
        }
        verdict = LOCK_VERDICT_FAILED;
        return;
    }

    have_key = true;
    lock_state = LOCK_OPEN;
    right(&keyboard);
    save_tries();

    bool at_boot = j->with_person && (j->person.flags & PEOPLE_AT_BOOT) != 0;

    if (at_boot) {
        /* Signed in at boot (D18): the machine key stays beside the lock,
         * and goes only if the person cannot be written to say so. */
        tell("now has a password; the machine key stays, to sign its person in "
             "at boot", 0,
             false, NULL);
    } else if (!remove_machine_key()) {
        key_on_disk_too = true;
        tell("now has a password; couldn't remove the machine key, will try "
             "again at", 0,
             false, " the next right password");
    } else {
        tell(forgot ? "a new password, and an empty keyring that opens with it"
                    : "now has a password; the machine key is gone from the "
                      "disk",
             0, false, NULL);
    }

    /* The first person (D16): after the password, so a machine whose
     * people file could not be written still opens - with the password
     * alone, as one set before the names. */
    if (j->with_person) {
        if (write_people(&j->person)) {
            tell("the first person of this machine: ", 0, false, j->person.short_name);
        } else {
            tell("couldn't write the people file; the lock asks for no name", 0, false, NULL);
            if (at_boot && !remove_machine_key()) {
                key_on_disk_too = true;
            }
        }
    }

    verdict = LOCK_VERDICT_RIGHT;
    if (forgot) {
        answer_held();
    }
}

static void finish_change(struct job *j)
{
    if (!keyboard_says(j)) {
        return;
    }

    /* The same file key under the new password and a new salt: the
     * keyring itself is not rewritten. */
    verdict = write_lock(&j->made, j->derived, key) ? LOCK_VERDICT_RIGHT : LOCK_VERDICT_FAILED;
}

static void finish_remove(struct job *j)
{
    if (!keyboard_says(j)) {
        return;
    }

    if (diskask(&disk, DISK_OP_WRITE, KEY_PATH, 0, 0, 0, -1, key, sizeof key) != 0) {
        verdict = LOCK_VERDICT_FAILED;
        return;
    }

    /* The step that decides, the other way. */
    key_place = KEYFILE_PLACE_FILE;
    if (!save()) {
        key_place = KEYFILE_PLACE_PASSWORD;
        (void)remove_machine_key();
        verdict = LOCK_VERDICT_FAILED;
        return;
    }

    (void)finish_removal();
    tell("removed the password; the machine key is beside the keyring again", 0, false, NULL);
    verdict = LOCK_VERDICT_RIGHT;
}

/*
 * **Signing in at boot, on or off** (D18), once the password has said yes.
 * On: the machine key written beside the lock first, then the person's
 * flag - a power cut between them leaves a key the next right password
 * removes. Off: the flag cleared first, then the key zeroed and removed - a
 * cut between them leaves the same. Either way nothing opens at boot unless
 * both the flag and the key are there.
 */
static void finish_at_boot(struct job *j)
{
    struct person p;

    if (!keyboard_says(j)) {
        return;
    }

    p = person;

    if (j->at_boot) {
        if (diskask(&disk, DISK_OP_WRITE, KEY_PATH, 0, 0, 0, -1, key, sizeof key) != 0) {
            verdict = LOCK_VERDICT_FAILED;
            return;
        }
        p.flags |= PEOPLE_AT_BOOT;
        if (!write_people(&p)) {
            key_on_disk_too = true;
            verdict = LOCK_VERDICT_FAILED;
            return;
        }
        key_on_disk_too = false;
        tell("signs its person in at boot; the machine key is beside the lock", 0, false,
             NULL);
    } else {
        p.flags &= ~PEOPLE_AT_BOOT;
        if (!write_people(&p)) {
            verdict = LOCK_VERDICT_FAILED;
            return;
        }
        if (!remove_machine_key()) {
            key_on_disk_too = true;
        }
        tell("asks for the password at boot again; the machine key is gone from "
             "the disk", 0,
             false, NULL);
    }

    verdict = LOCK_VERDICT_RIGHT;
}

static void describe(struct lock_reply *rp, bool login, uint32_t ipv4);

/* A CHECK from the network: counted for its address and the network, and
 * answered - it was held. It unseals nothing. */
/* Tells the firewall of a wrong password from another machine. */
static void tell_firewall(uint32_t from_ipv4)
{
    if (firewall >= 0 && from_ipv4 != 0) {
        (void)kosmos_pulse(firewall, from_ipv4, 0);
    }
}

static void finish_check(struct job *j)
{
    static struct message out;
    struct lock_reply *rp = (struct lock_reply *)out.data;
    struct address *a = address_for(j->from_ipv4, true);

    memset(&out, 0, sizeof out);
    out.length = sizeof *rp;

    if (j->failed) {
        rp->verdict = LOCK_VERDICT_FAILED;
    } else if (j->right) {
        right(&a->c);
        right(&network);
        save_tries();
        rp->verdict = LOCK_VERDICT_RIGHT;
    } else {
        wrong(&a->c, ADDRESS_FREE);
        wrong(&network, NETWORK_FREE);
        save_tries();
        rp->error = LOCK_ERR_WRONG;
        rp->verdict = LOCK_VERDICT_WRONG;
        tell_firewall(j->from_ipv4);
    }

    describe(rp, true, j->from_ipv4);
    (void)kosmos_reply(j->sender, &out);
    memset(out.data, 0, sizeof out.data);
}

/* The worker is done: what it found, done here, where everything is held. */
static void finished(void)
{
    struct job *j = &job;

    (void)__atomic_load_n(&job_posted, __ATOMIC_ACQUIRE);
    busy = false;

    switch (j->op) {
    case LOCK_OP_UNLOCK:
        if (keyboard_says(j)) {
            verdict = LOCK_VERDICT_RIGHT;
        }
        break;
    case LOCK_OP_SET:
        finish_set(j, false);
        break;
    case LOCK_OP_FORGOT:
        finish_set(j, true);
        break;
    case LOCK_OP_CHANGE:
        finish_change(j);
        break;
    case LOCK_OP_REMOVE:
        finish_remove(j);
        break;
    case LOCK_OP_AT_BOOT:
        finish_at_boot(j);
        break;
    case LOCK_OP_MEASURE:
        if (!j->failed) {
            check_ms = (uint32_t)(j->took * 1000u / hz);
        }
        break;
    case LOCK_OP_CHECK:
        finish_check(j);
        break;
    default:
        break;
    }

    checks++;
    memset(j, 0, sizeof *j);
    pulse_done();
}

/*
 * ------------------------------------------------------------------------
 * The lock's two doors.
 * ------------------------------------------------------------------------
 */

static size_t characters(const uint8_t *s, size_t bytes)
{
    size_t n = 0;

    for (size_t i = 0; i < bytes; i++) {
        if ((s[i] & 0xc0u) != 0x80u) {
            n++;
        }
    }

    return n;
}

/* ASCII letters folded to lower case; every other byte as it is. */
static unsigned char folded(unsigned char c)
{
    return c >= 'A' && c <= 'Z' ? (unsigned char)(c - 'A' + 'a') : c;
}

/* `text` the same as the NUL-padded `field`, letters in any case, every
 * byte looked at whatever the answer. */
static bool same_name(const char *text, size_t bytes, const char *field, size_t room)
{
    unsigned diff = bytes > room ? 1u : 0u;

    for (size_t i = 0; i < room; i++) {
        unsigned char a = i < bytes ? folded((unsigned char)text[i]) : 0;
        diff |= (unsigned)(a ^ folded((unsigned char)field[i]));
    }

    return diff == 0 && bytes > 0;
}

/* The name typed at the lock is this machine's person: their user name or
 * their full name. */
static bool name_is_theirs(const char *text, size_t bytes)
{
    bool a = same_name(text, bytes, person.short_name, sizeof person.short_name);
    bool b = same_name(text, bytes, person.full_name, sizeof person.full_name);

    return a | b;
}

/* A user name: lower-case letters, digits and '-', not first; at most
 * PEOPLE_SHORT_MAX - 1 bytes, so it is a folder's name and NUL-ended. */
static bool good_short(const char *t, size_t n)
{
    if (n == 0 || n >= PEOPLE_SHORT_MAX || t[0] == '-') {
        return false;
    }

    for (size_t i = 0; i < n; i++) {
        char c = t[i];

        if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-')) {
            return false;
        }
    }

    return true;
}

/* A picture's name (D17): lower-case letters and '-', shorter than its
 * field, or nothing. Which pictures exist is the desktop's business; the
 * keyring only keeps the name, and a name it would not keep never arrives. */
static bool good_picture(const char *t, size_t field)
{
    size_t n = 0;

    while (n < field && t[n] != '\0') {
        char c = t[n++];

        if (!((c >= 'a' && c <= 'z') || c == '-')) {
            return false;
        }
    }

    return n < field && n < PEOPLE_PICTURE_MAX;
}

/* A full name: UTF-8 with no control characters, shorter than its field. */
static bool good_full(const char *t, size_t n)
{
    if (n >= PEOPLE_FULL_MAX) {
        return false;
    }

    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)t[i];

        if (c < 0x20u || c == 0x7fu) {
            return false;
        }
    }

    return true;
}

/* `/Keyring/people`, read: the first person, when the file is one. */
static void read_people(void)
{
    long size = file_size(PEOPLE_PATH);
    const struct people_head *h;

    have_person = false;
    memset(&person, 0, sizeof person);

    if (size < (long)(sizeof *h + sizeof person)
        || size > (long)(sizeof *h + PEOPLE_MOST * sizeof person)
        || diskask(&disk, DISK_OP_READ, PEOPLE_PATH, 0, 0, (uint64_t)size, -1, NULL, 0) != 0
        || diskask_said(&disk)->length != (uint32_t)size) {
        if (size >= 0) {
            tell("can't read the people file; the lock asks for no name", 0, false, NULL);
        }
        return;
    }

    h = (const struct people_head *)diskask_said(&disk)->u.data;
    if (memcmp(h->magic, PEOPLE_MAGIC, sizeof h->magic) != 0 || h->version != PEOPLE_VERSION
        || h->count == 0
        || (uint64_t)size != sizeof *h + (uint64_t)h->count * sizeof person) {
        tell("can't read the people file; the lock asks for no name", 0, false, NULL);
        return;
    }

    memcpy(&person, (const char *)h + sizeof *h, sizeof person);
    person.short_name[sizeof person.short_name - 1] = '\0';
    person.full_name[sizeof person.full_name - 1] = '\0';
    if (!good_picture(person.picture, sizeof person.picture)) {
        memset(person.picture, 0, sizeof person.picture);
    }
    have_person = good_short(person.short_name, strlen(person.short_name));
}

/* `/Keyring/people`, written whole with one person: the journal leaves the
 * old file or the new one. */
static bool write_people(const struct person *p)
{
    static uint8_t out[sizeof(struct people_head) + sizeof(struct person)];
    struct people_head h;

    memset(&h, 0, sizeof h);
    memcpy(h.magic, PEOPLE_MAGIC, sizeof h.magic);
    h.version = PEOPLE_VERSION;
    h.count = 1;
    memcpy(out, &h, sizeof h);
    memcpy(out + sizeof h, p, sizeof *p);

    if (diskask(&disk, DISK_OP_WRITE, PEOPLE_PATH, 0, 0, 0, -1, out, sizeof out) != 0) {
        return false;
    }

    person = *p;
    have_person = true;
    return true;
}

/* A new lock's parameters: a new salt, and passes 0 - measured here - or
 * those of the lock it replaces. */
static bool new_lock(struct lockfile *l, const struct lock_request *rq, uint32_t passes)
{
    memset(l, 0, sizeof *l);
    l->kdf = LOCKFILE_KDF_ARGON2ID;
    l->memory_kib = LOCK_MEMORY_KIB;
    l->lanes = LOCK_LANES;
    l->passes = passes;
    l->set_unix = now();
    l->hint_bytes = rq->hint_bytes;
    memcpy(l->hint, rq->hint, rq->hint_bytes);

    return kosmos_entropy(l->salt, sizeof l->salt) == (long)sizeof l->salt;
}

static void hand_secret(const struct lock_request *rq)
{
    job.secret_bytes = rq->secret_bytes;
    memcpy(job.secret, rq->secret, rq->secret_bytes);
    job.check = lock;
    job.lock_bytes = lock_size;
    memcpy(job.lock_file, lock_file, lock_size);
    job.verify = true;
}

static void hand_fresh(const struct lock_request *rq)
{
    job.fresh_bytes = rq->fresh_bytes;
    memcpy(job.fresh, rq->fresh, rq->fresh_bytes);
    job.make = true;
}

static void lock_op(const struct lock_request *rq, struct lock_reply *rp)
{
    bool needs_password = rq->op == LOCK_OP_UNLOCK || rq->op == LOCK_OP_CHANGE
                       || rq->op == LOCK_OP_REMOVE || rq->op == LOCK_OP_AT_BOOT;
    bool needs_fresh = rq->op == LOCK_OP_SET || rq->op == LOCK_OP_CHANGE
                    || rq->op == LOCK_OP_FORGOT;

    if (rq->op == LOCK_OP_STATE) {
        return;
    }

    if (rq->op == LOCK_OP_CHECK) {
        rp->error = LOCK_ERR_NOT_THIS_DOOR;
        return;
    }

    if (rq->op < LOCK_OP_UNLOCK || rq->op > LOCK_OP_AT_BOOT) {
        rp->error = LOCK_ERR_BAD_OP;
        return;
    }

    /* Signing in at boot is for one person's own machine (D18): a machine
     * with nobody in `people` has nobody to sign in. */
    if (rq->op == LOCK_OP_AT_BOOT && !have_person) {
        rp->error = LOCK_ERR_NO_PERSON;
        return;
    }

    if (rq->op == LOCK_OP_SET && (rq->flags & LOCK_FLAG_AT_BOOT) != 0 && rq->name_bytes == 0) {
        rp->error = LOCK_ERR_NO_PERSON;
        return;
    }

    if (needs_password && lock_state == LOCK_NONE) {
        rp->error = LOCK_ERR_NO_PASSWORD;
        return;
    }

    if (rq->op == LOCK_OP_SET && lock_state != LOCK_NONE) {
        rp->error = LOCK_ERR_HAS_PASSWORD;
        return;
    }

    if (rq->op == LOCK_OP_FORGOT && (!forgot_boot || lock_state != LOCK_SEALED)) {
        rp->error = LOCK_ERR_NOT_FORGOT;
        return;
    }

    if ((rq->op == LOCK_OP_SET || rq->op == LOCK_OP_FORGOT) && !disk_ok) {
        rp->error = LOCK_ERR_NO_DISK;
        return;
    }

    if (rq->op == LOCK_OP_SET && !have_key) {
        rp->error = LOCK_ERR_NO_DISK;
        return;
    }

    if ((rq->op == LOCK_OP_SET || rq->op == LOCK_OP_FORGOT) && rq->name_bytes > 0
        && (!good_short(rq->name, rq->name_bytes) || !good_full(rq->full, rq->full_bytes)
            || !good_picture(rq->picture, sizeof rq->picture))) {
        rp->error = LOCK_ERR_BAD_NAME;
        return;
    }

    if (needs_fresh && characters(rq->fresh, rq->fresh_bytes) < LOCK_SECRET_LEAST) {
        rp->error = LOCK_ERR_TOO_SHORT;
        return;
    }

    if (needs_password && wait_left(&keyboard) > 0) {
        rp->error = LOCK_ERR_WAIT;
        return;
    }

    if (busy || !worker_open) {
        rp->error = LOCK_ERR_BUSY;
        return;
    }

    memset(&job, 0, sizeof job);
    job.op = rq->op;

    switch (rq->op) {
    case LOCK_OP_UNLOCK:
        hand_secret(rq);
        job.name_wrong = have_person && !name_is_theirs(rq->name, rq->name_bytes);
        break;
    case LOCK_OP_REMOVE:
        hand_secret(rq);
        break;
    case LOCK_OP_CHANGE:
        hand_secret(rq);
        hand_fresh(rq);
        if (!new_lock(&job.made, rq, lock.passes)) {
            memset(&job, 0, sizeof job);
            rp->error = LOCK_ERR_NO_DISK;
            return;
        }
        break;
    case LOCK_OP_SET:
    case LOCK_OP_FORGOT:
        hand_fresh(rq);
        if (rq->name_bytes > 0) {
            const char *full = rq->full_bytes > 0 ? rq->full : rq->name;
            size_t full_bytes = rq->full_bytes > 0 ? rq->full_bytes : rq->name_bytes;

            job.with_person = true;
            memcpy(job.person.short_name, rq->name, rq->name_bytes);
            memcpy(job.person.full_name, full, full_bytes);
            memcpy(job.person.picture, rq->picture, strlen(rq->picture));
            job.person.kind = PEOPLE_ADMIN;
            if (rq->op == LOCK_OP_SET && (rq->flags & LOCK_FLAG_AT_BOOT) != 0) {
                job.person.flags |= PEOPLE_AT_BOOT;
            }
            job.person.made_at = now();
        }
        if (!new_lock(&job.made, rq, 0)) {
            memset(&job, 0, sizeof job);
            rp->error = LOCK_ERR_NO_DISK;
            return;
        }
        break;
    case LOCK_OP_AT_BOOT:
        hand_secret(rq);
        job.at_boot = (rq->flags & LOCK_FLAG_AT_BOOT) != 0;
        break;
    case LOCK_OP_MEASURE:
        job.measure = true;
        if (lock_present) {
            job.check = lock;
        } else {
            job.check.kdf = LOCKFILE_KDF_ARGON2ID;
            job.check.memory_kib = LOCK_MEMORY_KIB;
            job.check.lanes = LOCK_LANES;
            job.check.passes = LOCK_PASSES_LEAST;
        }
        break;
    default:
        break;
    }

    post();
}

/* CHECK is held: true when its reply is the worker's to give. */
static bool login_op(const struct lock_request *rq, struct lock_reply *rp, uint64_t sender)
{
    struct address *a;

    if (rq->op == LOCK_OP_STATE) {
        return false;
    }

    if (rq->op != LOCK_OP_CHECK) {
        rp->error = LOCK_ERR_NOT_THIS_DOOR;
        return false;
    }

    if (lock_state == LOCK_NONE) {
        rp->error = LOCK_ERR_NO_PASSWORD;
        return false;
    }

    a = address_for(rq->from_ipv4, false);
    if ((a != NULL && wait_left(&a->c) > 0) || wait_left(&network) > 0) {
        rp->error = LOCK_ERR_WAIT;
        tell_firewall(rq->from_ipv4);
        return false;
    }

    if (busy || !worker_open) {
        rp->error = LOCK_ERR_BUSY;
        return false;
    }

    memset(&job, 0, sizeof job);
    job.op = LOCK_OP_CHECK;
    job.sender = sender;
    job.from_ipv4 = rq->from_ipv4;
    hand_secret(rq);
    /* A name with it - SSH's user name (`docs/ssh.md`, decision 8) - that
     * is not this machine's person: the same hash, and a wrong password's
     * answer, so neither says which part was wrong. Telnet sends none. */
    job.name_wrong = rq->name_bytes > 0 && have_person
                     && !name_is_theirs(rq->name, rq->name_bytes);
    post();
    return true;
}

/* How the machine stands, as each door may be told it. */
static void describe(struct lock_reply *rp, bool login, uint32_t ipv4)
{
    rp->state = lock_state;
    rp->checks = checks;

    if (login) {
        struct address *a = address_for(ipv4, false);
        uint32_t mine = a != NULL ? wait_left(&a->c) : 0, all = wait_left(&network);

        rp->tries = a != NULL ? a->c.tries : 0;
        rp->wait_seconds = mine > all ? mine : all;
        return;
    }

    rp->verdict = verdict;
    rp->named = have_person && lock_present ? 1u : 0u;
    rp->at_boot = rp->named && (person.flags & PEOPLE_AT_BOOT) != 0 ? 1u : 0u;
    if (rp->named) {
        memcpy(rp->picture, person.picture, sizeof rp->picture);
        rp->picture[sizeof rp->picture - 1] = '\0';
        _Static_assert(sizeof person.short_name <= sizeof rp->name, "a user name fits");
        memcpy(rp->name, person.short_name, sizeof person.short_name);
        rp->name[sizeof rp->name - 1] = '\0';
    }
    rp->tries = keyboard.tries;
    rp->wait_seconds = wait_left(&keyboard);
    rp->check_ms = check_ms;
    rp->forgot = forgot_boot ? 1u : 0u;

    if (lock_present) {
        rp->passes = lock.passes;
        rp->memory_kib = lock.memory_kib;

        /* The hint after three wrong tries, as macOS shows it - anybody
         * with the disk can read it, and the Lock page says so. */
        if (keyboard.tries >= KEYBOARD_FREE) {
            rp->hint_bytes = lock.hint_bytes;
            memcpy(rp->hint, lock.hint, lock.hint_bytes);
        }
    }
}

static void answer_lock(struct message *msg, uint64_t sender, bool login)
{
    static struct message out;
    struct lock_request *rq = (struct lock_request *)msg->data;
    struct lock_reply *rp = (struct lock_reply *)out.data;
    bool held_reply = false;
    uint32_t from = msg->length == sizeof *rq ? rq->from_ipv4 : 0;

    memset(&out, 0, sizeof out);
    out.length = sizeof *rp;

    if (msg->cap_plus_one) {
        kosmos_cap_drop((long)msg->cap_plus_one - 1);
    }

    if (msg->length != sizeof *rq || (rq->flags & ~LOCK_FLAG_AT_BOOT) != 0) {
        rp->error = LOCK_ERR_BAD_OP;
    } else if (rq->secret_bytes > LOCK_SECRET_MAX || rq->fresh_bytes > LOCK_SECRET_MAX
               || rq->hint_bytes > LOCK_HINT_MAX || rq->name_bytes > LOCK_NAME_MAX
               || rq->full_bytes > LOCK_NAME_MAX) {
        rp->error = LOCK_ERR_TOO_LONG;
    } else if (login) {
        held_reply = login_op(rq, rp, sender);
    } else {
        lock_op(rq, rp);
    }

    memset(msg->data, 0, sizeof msg->data);

    if (!held_reply) {
        describe(rp, login, from);
        (void)kosmos_reply(sender, &out);
    }

    memset(out.data, 0, sizeof out.data);
}

/*
 * ------------------------------------------------------------------------
 * At boot: where the key is.
 * ------------------------------------------------------------------------
 */

static void start(void)
{
    long place;

    read_people();
    place = keyring_place();

    bool key_there = file_size(KEY_PATH) >= 0;
    int lock_read = read_lock();
    char word[16];
    long n = kosmos_boot_option("opt/kosmos/lock", word, sizeof word - 1);

    forgot_boot = n == 6 && memcmp(word, "forgot", 6) == 0;

    if (lock_read < 0) {
        /* A lock that is not one: kept aside, as a keyring that does not
         * open is. Without the machine key the keyring it sealed cannot be
         * opened either, and is kept aside in turn by `open_file`. */
        set_aside(LOCK_PATH, "is not a lock Kosmos can read");
    }

    if (!lock_present) {
        if (place == KEYFILE_PLACE_PASSWORD && !key_there) {
            tell("the keyring needs a password and its lock is gone; Kosmos "
                 "moves it", 0,
                 false, " aside if it doesn't open");
        }

        key_place = KEYFILE_PLACE_FILE;
        lock_state = LOCK_NONE;
        have_key = load_key();
        if (have_key) {
            open_file();
            take_back();
        }
        return;
    }

    load_tries();

    if (key_there) {
        have_key = load_key();

        if (place != KEYFILE_PLACE_PASSWORD) {
            /* A password set and cut short before the keyring said so, or
             * one removed and cut short after: either way, none. */
            key_place = KEYFILE_PLACE_FILE;
            if (have_key) {
                open_file();
                take_back();
            }
            delete_file(LOCK_PATH);
            delete_file(TRIES_PATH);
            lock_present = false;
            lock_state = LOCK_NONE;
            right(&keyboard);
            right(&network);
            tell("a password change didn't finish; the machine still has no "
                 "password", 0,
                 false, NULL);
            return;
        }

        /* A password, and its person asked to be signed in at boot (D18):
         * the key beside the lock is meant, and stays. */
        if (have_person && (person.flags & PEOPLE_AT_BOOT) != 0) {
            key_place = KEYFILE_PLACE_PASSWORD;
            key_on_disk_too = false;
            lock_state = LOCK_OPEN;
            if (have_key) {
                open_file();
                take_back();
            }
            tell("signed its person in at boot, as they chose: ", 0, false, person.short_name);
            return;
        }

        /* A password, and the machine key left by a power cut: it opens
         * with the key this once, and the key goes after the next right
         * password, which shows the lock opens. */
        key_place = KEYFILE_PLACE_PASSWORD;
        key_on_disk_too = true;
        lock_state = LOCK_OPEN;
        if (have_key) {
            open_file();
            take_back();
        }
        tell("has a password, with the machine key still beside it; the key "
             "goes", 0,
             false, " after the next right password");
        return;
    }

    /* The ordinary boot of a machine with a password. A keyring whose place
     * says 0 here is a removal committed without its machine key; it is
     * finished once the password opens it. */
    key_place = place == KEYFILE_PLACE_FILE ? KEYFILE_PLACE_FILE : KEYFILE_PLACE_PASSWORD;
    have_key = false;
    lock_state = LOCK_SEALED;
    tell(forgot_boot ? "locked; this boot can set a new password and start an "
                       "empty keyring (lock=forgot)"
                     : "locked; it opens when you type the password",
         0, false, NULL);
}

/*
 * ------------------------------------------------------------------------
 * The `ssh` door (`sshkeyproto.h`, `docs/ssh.md` S3): the host key, and
 * the keys let in. Both are kept beside the seal rather than in it, so a
 * sealed keyring answers this door as an open one does.
 * ------------------------------------------------------------------------
 */

static const char SSH_HOST_PATH[] = "/Keyring/ssh-host-key";
static const char SSH_KEYS_PATH[] = "/Keyring/ssh-keys";
/* The list's second shape, since 0.12.178: each key with when it was let
 * in and when it last signed somebody in. The first, `KSSHKEY1`, had the
 * key and its name only; a list in it is read with its dates 0 and
 * written in the second the next time it changes. */
static const char SSH_KEYS_MAGIC[8] = { 'K', 'S', 'S', 'H', 'K', 'E', 'Y', '2' };
static const char SSH_KEYS_MAGIC_1[8] = { 'K', 'S', 'S', 'H', 'K', 'E', 'Y', '1' };

struct ssh_allowed {
    uint8_t  key[32];
    char     name[SSHKEY_NAME_MAX];
    uint64_t added, used;           /* seconds since 1970; 0 when not known */
};

#define SSH_ALLOWED_1 (32 + SSHKEY_NAME_MAX)    /* a key in the first shape */

static uint8_t ssh_seed[32], ssh_pub[32];
static bool ssh_have_host;
static struct ssh_allowed *ssh_keys;
static size_t ssh_keys_n, ssh_keys_room;
static bool ssh_keys_read;

/* The host key: read, or made and written the first time. */
static bool ssh_host(void)
{
    long size;

    if (ssh_have_host) {
        return true;
    }
    if (!disk_ok) {
        return false;
    }

    size = file_size(SSH_HOST_PATH);
    if (size == (long)sizeof ssh_seed
        && diskask(&disk, DISK_OP_READ, SSH_HOST_PATH, 0, 0, sizeof ssh_seed, -1, NULL, 0) == 0
        && diskask_said(&disk)->length == sizeof ssh_seed) {
        memcpy(ssh_seed, diskask_said(&disk)->u.data, sizeof ssh_seed);
        memset(disk.rep.data, 0, sizeof disk.rep.data);
    } else {
        if (size >= 0) {
            set_aside(SSH_HOST_PATH, "is not a host key");
        }
        if (kosmos_entropy(ssh_seed, sizeof ssh_seed) != (long)sizeof ssh_seed
            || diskask(&disk, DISK_OP_WRITE, SSH_HOST_PATH, 0, 0, 0, -1, ssh_seed,
                       sizeof ssh_seed) != 0) {
            memset(ssh_seed, 0, sizeof ssh_seed);
            tell("couldn't make an SSH host key", 0, false, NULL);
            return false;
        }
        tell("made an SSH host key for this machine, at ", 0, false, SSH_HOST_PATH);
    }

    ed25519_public(ssh_pub, ssh_seed);
    ssh_have_host = true;
    return true;
}

static bool ssh_keys_grow(size_t want)
{
    struct ssh_allowed *more;
    size_t room = ssh_keys_room ? ssh_keys_room : 8;

    while (room < want) {
        room *= 2;
    }
    if (room == ssh_keys_room) {
        return true;
    }
    more = realloc(ssh_keys, room * sizeof *more);
    if (!more) {
        return false;
    }
    ssh_keys = more;
    ssh_keys_room = room;
    return true;
}

/* The keys let in, read once. A file that is not the list is set aside. */
static void ssh_keys_load(void)
{
    struct region r;
    size_t bytes;

    if (ssh_keys_read || !disk_ok) {
        return;
    }
    ssh_keys_read = true;
    if (file_size(SSH_KEYS_PATH) < 0 || !file_read(SSH_KEYS_PATH, &r, &bytes)) {
        return;
    }
    bool first = bytes >= sizeof SSH_KEYS_MAGIC
                 && memcmp(r.at, SSH_KEYS_MAGIC_1, sizeof SSH_KEYS_MAGIC_1) == 0;
    size_t each = first ? SSH_ALLOWED_1 : sizeof(struct ssh_allowed);
    if (bytes < sizeof SSH_KEYS_MAGIC
        || (!first && memcmp(r.at, SSH_KEYS_MAGIC, sizeof SSH_KEYS_MAGIC) != 0)
        || (bytes - sizeof SSH_KEYS_MAGIC) % each != 0) {
        region_free(&r);
        set_aside(SSH_KEYS_PATH, "is not a list of keys");
        return;
    }
    size_t n = (bytes - sizeof SSH_KEYS_MAGIC) / each;
    if (ssh_keys_grow(n)) {
        for (size_t i = 0; i < n; i++) {
            const uint8_t *at = (const uint8_t *)r.at + sizeof SSH_KEYS_MAGIC + i * each;
            memset(&ssh_keys[i], 0, sizeof ssh_keys[i]);
            memcpy(&ssh_keys[i], at, each);
            ssh_keys[i].name[SSHKEY_NAME_MAX - 1] = '\0';
        }
        ssh_keys_n = n;
    }
    region_free(&r);
}

static bool ssh_keys_save(void)
{
    struct region r;
    size_t bytes = sizeof SSH_KEYS_MAGIC + ssh_keys_n * sizeof(struct ssh_allowed);
    uint32_t e;

    if (!disk_ok || !region_make(&r, bytes)) {
        return false;
    }
    memcpy(r.at, SSH_KEYS_MAGIC, sizeof SSH_KEYS_MAGIC);
    if (ssh_keys_n) {
        memcpy(r.at + sizeof SSH_KEYS_MAGIC, ssh_keys, ssh_keys_n * sizeof(struct ssh_allowed));
    }
    e = diskask(&disk, DISK_OP_WRITE, SSH_KEYS_PATH, DISK_REGION, 0, (uint64_t)bytes, r.cap, NULL, 0);
    region_free(&r);
    return e == 0;
}

static long ssh_key_at(const uint8_t key[32])
{
    for (size_t i = 0; i < ssh_keys_n; i++) {
        if (memcmp(ssh_keys[i].key, key, 32) == 0) {
            return (long)i;
        }
    }
    return -1;
}

static void answer_ssh(struct message *msg, uint64_t sender)
{
    static struct message out;
    const struct sshkey_request *rq = (const struct sshkey_request *)msg->data;
    struct sshkey_reply *rp = (struct sshkey_reply *)out.data;
    long at;

    memset(&out, 0, sizeof out);
    out.length = sizeof *rp;
    if (msg->cap_plus_one) {
        kosmos_cap_drop((long)msg->cap_plus_one - 1);
    }

    if (msg->length != sizeof *rq) {
        rp->error = SSHKEY_ERR_BAD_OP;
    } else if (!disk_ok) {
        rp->error = SSHKEY_ERR_NO_DISK;
    } else {
        ssh_keys_load();
        switch (rq->op) {
        case SSHKEY_OP_HOST:
            if (!ssh_host()) rp->error = SSHKEY_ERR_DISK;
            else memcpy(rp->key, ssh_pub, 32);
            break;
        case SSHKEY_OP_REKEY: {
            /* Written over the old one, so the old seed is gone from the
             * disk as well as from here; `sshd` asks for the host key on
             * each connection, so the next one is answered with this. */
            uint8_t seed[32];
            if (kosmos_entropy(seed, sizeof seed) != (long)sizeof seed
                || diskask(&disk, DISK_OP_WRITE, SSH_HOST_PATH, 0, 0, 0, -1, seed,
                           sizeof seed) != 0) {
                memset(seed, 0, sizeof seed);
                rp->error = SSHKEY_ERR_DISK;
                break;
            }
            memcpy(ssh_seed, seed, sizeof seed);
            memset(seed, 0, sizeof seed);
            ed25519_public(ssh_pub, ssh_seed);
            ssh_have_host = true;
            memcpy(rp->key, ssh_pub, 32);
            tell("made a new SSH host key for this machine, at ", 0, false, SSH_HOST_PATH);
            break;
        }
        case SSHKEY_OP_USED:
            at = ssh_key_at(rq->key);
            if (at < 0) {
                rp->error = SSHKEY_ERR_NONE;
                break;
            }
            ssh_keys[at].used = now();
            if (!ssh_keys_save()) {
                rp->error = SSHKEY_ERR_DISK;
            }
            break;
        case SSHKEY_OP_SIGN:
            if (!ssh_host()) rp->error = SSHKEY_ERR_DISK;
            else ed25519_sign(rp->sig, rq->data, sizeof rq->data, ssh_seed, ssh_pub);
            break;
        case SSHKEY_OP_ALLOWED:
            /* `name` is the user name asked for: on a machine with a
             * person, theirs or nobody's (decision 8). */
            at = ssh_key_at(rq->key);
            if (at >= 0 && have_person
                && !name_is_theirs(rq->name, strnlen(rq->name, sizeof rq->name))) {
                at = -1;
            }
            rp->count = at >= 0;
            if (at >= 0) {
                memcpy(rp->name, ssh_keys[at].name, SSHKEY_NAME_MAX);
            }
            break;
        case SSHKEY_OP_LIST:
            rp->count = (uint32_t)ssh_keys_n;
            if (rq->index >= ssh_keys_n) {
                rp->error = SSHKEY_ERR_NONE;
            } else {
                memcpy(rp->key, ssh_keys[rq->index].key, 32);
                memcpy(rp->name, ssh_keys[rq->index].name, SSHKEY_NAME_MAX);
                rp->added = ssh_keys[rq->index].added;
                rp->used = ssh_keys[rq->index].used;
            }
            break;
        case SSHKEY_OP_ADD: {
            char name[SSHKEY_NAME_MAX];
            memcpy(name, rq->name, sizeof name);
            name[sizeof name - 1] = '\0';
            at = ssh_key_at(rq->key);
            if (at < 0) {
                if (!ssh_keys_grow(ssh_keys_n + 1)) {
                    rp->error = SSHKEY_ERR_DISK;
                    break;
                }
                at = (long)ssh_keys_n++;
                memset(&ssh_keys[at], 0, sizeof ssh_keys[at]);
                memcpy(ssh_keys[at].key, rq->key, 32);
                ssh_keys[at].added = now();
            }
            memset(ssh_keys[at].name, 0, SSHKEY_NAME_MAX);
            memcpy(ssh_keys[at].name, name, strlen(name));
            if (!ssh_keys_save()) {
                rp->error = SSHKEY_ERR_DISK;
            }
            rp->count = (uint32_t)ssh_keys_n;
            break;
        }
        case SSHKEY_OP_REMOVE:
            at = ssh_key_at(rq->key);
            if (at < 0) {
                rp->error = SSHKEY_ERR_NONE;
                break;
            }
            memmove(&ssh_keys[at], &ssh_keys[at + 1],
                    (ssh_keys_n - (size_t)at - 1) * sizeof *ssh_keys);
            ssh_keys_n--;
            if (!ssh_keys_save()) {
                rp->error = SSHKEY_ERR_DISK;
            }
            rp->count = (uint32_t)ssh_keys_n;
            break;
        default:
            rp->error = SSHKEY_ERR_BAD_OP;
            break;
        }
    }

    memset(msg->data, 0, sizeof msg->data);
    (void)kosmos_reply(sender, &out);
    memset(out.data, 0, sizeof out.data);
}

/*
 * ------------------------------------------------------------------------
 * The `sshclient` door's other half (`sshkeyproto.h`, SSHID_*): this
 * computer's key, made once, signing for whoever holds the door.
 * ------------------------------------------------------------------------
 */

static const char SSH_ID_SERVICE[] = "this computer";
static const char SSH_ID_ACCOUNT[] = "ed25519";

/* The key's record, made when `make` and there is none: NULL, and why. */
static struct key_record *ssh_id(bool make, uint32_t *error, bool *made)
{
    struct key_record *r = by_name(KEY_KIND_SSH_ID, SSH_ID_SERVICE, SSH_ID_ACCOUNT);

    *made = false;
    if (r != NULL && r->secret_bytes == 32) {
        return r;
    }
    if (r != NULL || !make) {
        *error = SSHID_ERR_BAD_OP;      /* a record of another shape: not ours to sign with */
        return NULL;
    }
    if (!grow(count + 1)) {
        *error = SSHID_ERR_DISK;
        return NULL;
    }

    r = &records[count];
    memset(r, 0, sizeof *r);
    if (kosmos_entropy(r->secret, 32) != 32) {
        memset(r, 0, sizeof *r);
        *error = SSHID_ERR_DISK;
        return NULL;
    }
    r->secret_bytes = 32;
    r->entry.id = next_id;
    r->entry.kind = KEY_KIND_SSH_ID;
    r->entry.created_unix = r->entry.modified_unix = now();
    put_text(r->entry.service, sizeof r->entry.service, SSH_ID_SERVICE);
    put_text(r->entry.account, sizeof r->entry.account, SSH_ID_ACCOUNT);
    put_text(r->entry.title, sizeof r->entry.title, "This computer's key");
    count++;
    next_id++;

    if (!save()) {
        memset(r, 0, sizeof *r);
        count--;
        next_id--;
        *error = SSHID_ERR_DISK;
        return NULL;
    }

    tell("made a key this computer signs in elsewhere with", 0, false, NULL);
    *made = true;
    return r;
}

static void answer_sshid(struct message *msg, uint64_t sender)
{
    static struct message out;
    const struct sshid_request *rq = (const struct sshid_request *)msg->data;
    struct sshid_reply *rp = (struct sshid_reply *)out.data;
    struct key_record *r;
    uint8_t pub[32];
    bool made = false;

    memset(&out, 0, sizeof out);
    out.length = sizeof *rp;

    if (msg->cap_plus_one) {
        kosmos_cap_drop((long)msg->cap_plus_one - 1);
    }

    if (msg->length != sizeof *rq
        || (rq->op != SSHID_OP_PUBLIC && rq->op != SSHID_OP_SIGN)
        || (rq->op == SSHID_OP_SIGN && (rq->bytes < 32 || rq->bytes > SSHID_DATA_MAX))) {
        rp->error = SSHID_ERR_BAD_OP;
    } else if (!have_key && !disk_ok) {
        rp->error = SSHID_ERR_NO_DISK;
    } else if (lock_state == LOCK_SEALED || !have_key) {
        rp->error = SSHID_ERR_LOCKED;
    } else if ((r = ssh_id(true, &rp->error, &made)) != NULL) {
        ed25519_public(pub, r->secret);
        memcpy(rp->key, pub, 32);
        rp->made = made ? 1 : 0;
        if (rq->op == SSHID_OP_SIGN) {
            struct sender_info who;

            ed25519_sign(rp->sig, rq->data, rq->bytes, r->secret, pub);
            r->entry.used_unix = now();
            r->entry.uses++;
            if (kosmos_sender(&who) == 0) {
                r->entry.used_by = who.id;
                memcpy(r->entry.used_by_name, who.name, sizeof r->entry.used_by_name - 1);
                r->entry.used_by_name[sizeof r->entry.used_by_name - 1] = '\0';
            }
            (void)save();       /* a use not dated on the disk is not worth refusing for */
        }
        memset(pub, 0, sizeof pub);
    }

    memset(msg->data, 0, sizeof msg->data);
    (void)kosmos_reply(sender, &out);
    memset(out.data, 0, sizeof out.data);
}

/*
 * **The long shape** (`keyproto.h`, *A long secret*): GET, PUT and REVEAL of
 * a secret up to KEY_LONG_SECRET_MAX, by the same rules of door and state as
 * the short one. A GET is never held while sealed: what waits for the
 * keyring to open is the short shape's, for the servers that start with it.
 */
static bool long_well_formed(const struct key_long_request *rq)
{
    return rq->reserved == 0
        && ended(rq->service, sizeof rq->service)
        && ended(rq->account, sizeof rq->account)
        && ended(rq->title, sizeof rq->title)
        && (rq->op == KEY_OP_GET || rq->op == KEY_OP_PUT || rq->op == KEY_OP_REVEAL);
}

static void answer_long(const struct key_long_request *rq, struct key_long_reply *rp,
                        bool managing, uint16_t own)
{
    struct key_record *r = NULL;

    rp->file = file_state;

    if (!long_well_formed(rq)) {
        rp->error = KEY_ERR_BAD_OP;
    } else if (!have_key && !disk_ok) {
        rp->error = rq->op == KEY_OP_PUT ? KEY_ERR_DISK : KEY_ERR_NONE;
    } else if (lock_state == LOCK_SEALED) {
        rp->error = KEY_ERR_LOCKED;
    } else if (!have_key) {
        rp->error = KEY_ERR_SEALED;
    } else if (rq->op == KEY_OP_REVEAL) {
        r = by_id(rq->id);
        if (!managing) {
            rp->error = KEY_ERR_NOT_THIS_DOOR;
        } else if (r == NULL) {
            rp->error = KEY_ERR_NONE;
        } else if (r->entry.kind == KEY_KIND_SSH_ID) {
            rp->id = r->entry.id;
            rp->error = KEY_ERR_NOT_THIS_DOOR;
        } else {
            rp->id = r->entry.id;
            rp->secret_bytes = r->secret_bytes;
            memcpy(rp->secret, r->secret, r->secret_bytes);
        }
    } else if (managing) {
        rp->error = KEY_ERR_NOT_THIS_DOOR;
    } else if (rq->op == KEY_OP_GET) {
        r = by_name(own, rq->service, rq->account);
        if (r == NULL) {
            rp->error = KEY_ERR_NONE;
        } else {
            used(r);
            rp->id = r->entry.id;
            rp->secret_bytes = r->secret_bytes;
            memcpy(rp->secret, r->secret, r->secret_bytes);
        }
    } else {
        rp->error = put_secret(own, rq->service, rq->account, rq->title, rq->flags, NULL,
                               rq->secret, rq->secret_bytes, KEY_LONG_SECRET_MAX, &r);
        if (rp->error == 0) {
            rp->id = r->entry.id;
        }
    }
}

static void answer(struct message *msg, uint64_t sender)
{
    static struct message out;
    struct key_request *rq = (struct key_request *)msg->data;
    struct key_reply *rp = (struct key_reply *)out.data;
    bool managing = false;
    uint16_t own = KEY_KIND_SMB;            /* the first endpoint, smbfs's */
    int role = DOOR_KEYS;

    /* The worker, done: answered at once, so it can wait for the next job,
     * and what it found is finished here. */
    if (worker_open && msg->tag != 0 && msg->tag == worker_token) {
        memset(&out, 0, sizeof out);
        (void)kosmos_reply(sender, &out);
        finished();
        return;
    }

    for (size_t d = 0; d < DOORS && msg->tag != 0; d++) {
        if (doors[d].open && msg->tag == doors[d].token) {
            managing = doors[d].role == DOOR_KEYS && doors[d].kind == 0;
            own = doors[d].kind;
            role = doors[d].role;
        }
    }

    if (role == DOOR_SSH) {
        answer_ssh(msg, sender);
        return;
    }
    /* `sshclient`: this computer's key by its own shape, and otherwise a
     * door like `mail`, for the passwords of kind SSH. */
    if (role == DOOR_SSHCLIENT) {
        if (msg->length == sizeof(struct sshid_request)
            && ((const struct sshid_request *)msg->data)->op >= SSHID_OP_FIRST) {
            answer_sshid(msg, sender);
            return;
        }
        role = DOOR_KEYS;
    }
    if (role != DOOR_KEYS) {
        answer_lock(msg, sender, role == DOOR_LOGIN);
        return;
    }

    memset(&out, 0, sizeof out);
    out.length = sizeof *rp;
    rp->file = file_state;
    rp->count = (uint32_t)count;

    if (msg->cap_plus_one) {
        kosmos_cap_drop((long)msg->cap_plus_one - 1);
    }

    if (msg->length == sizeof(struct key_long_request)) {
        memset(&out, 0, sizeof out);
        out.length = sizeof(struct key_long_reply);
        answer_long((const struct key_long_request *)msg->data,
                    (struct key_long_reply *)out.data, managing, own);
        memset(msg->data, 0, sizeof msg->data);
        (void)kosmos_reply(sender, &out);
        memset(out.data, 0, sizeof out.data);
        return;
    }

    if (msg->length != sizeof *rq || !request_well_formed(rq)) {
        rp->error = KEY_ERR_BAD_OP;
    } else if (!have_key && !disk_ok && rq->op != KEY_OP_STATE) {
        /* No disk: nothing is kept, and nothing can be - said as that, not
         * as a keyring that did not open. */
        rp->error = rq->op == KEY_OP_PUT ? KEY_ERR_DISK : KEY_ERR_NONE;
    } else if (lock_state == LOCK_SEALED && rq->op != KEY_OP_STATE) {
        /* Sealed under the password, and not yet typed: a GET that asked
         * to wait is held - answered when the keyring opens - and every
         * other request is told why there is nothing yet. */
        if (rq->op == KEY_OP_GET && !managing && (rq->entry.flags & KEY_WAIT_OPEN)
            && hold(sender, own, rq)) {
            memset(msg->data, 0, sizeof msg->data);
            return;
        }
        rp->error = KEY_ERR_LOCKED;
    } else if (!have_key && rq->op != KEY_OP_STATE) {
        rp->error = KEY_ERR_SEALED;
    } else {
        switch (rq->op) {
        case KEY_OP_LIST:
            op_list(rq, rp, managing, own);
            break;
        case KEY_OP_FORGET:
            op_forget(rq, rp, managing, own);
            break;
        case KEY_OP_GET:
            if (managing) rp->error = KEY_ERR_NOT_THIS_DOOR;
            else op_get(rq, rp, own);
            break;
        case KEY_OP_PUT:
            if (managing) rp->error = KEY_ERR_NOT_THIS_DOOR;
            else op_put(rq, rp, own);
            break;
        case KEY_OP_EDIT:
            if (!managing) rp->error = KEY_ERR_NOT_THIS_DOOR;
            else op_edit(rq, rp);
            break;
        case KEY_OP_STATE:
            if (!managing) rp->error = KEY_ERR_NOT_THIS_DOOR;
            break;
        case KEY_OP_REVEAL:
            if (!managing) rp->error = KEY_ERR_NOT_THIS_DOOR;
            else op_reveal(rq, rp);
            break;
        default:
            rp->error = KEY_ERR_BAD_OP;
            break;
        }
    }

    rp->count = (uint32_t)count;
    memset(msg->data, 0, sizeof msg->data);
    (void)kosmos_reply(sender, &out);
    memset(out.data, 0, sizeof out.data);
}

/*
 * ------------------------------------------------------------------------
 * The doors, and the loop.
 * ------------------------------------------------------------------------
 */

/* A door after the first: forwarded to `smb`, stamped, and the answer handed back. */
static void door_main(unsigned long which)
{
    static struct message in[DOORS], back[DOORS];
    struct door *d = &doors[which];

    for (;;) {
        uint64_t caller = 0;

        if (kosmos_receive(d->ep, &in[which], &caller, 0, 0) != 0) {
            return;
        }

        /* A capability with a `lock` request is the endpoint to pulse when a
         * hash is done: kept, the one before it let go. Any other is dropped. */
        if (in[which].cap_plus_one) {
            long cap = (long)in[which].cap_plus_one - 1;

            if (d->role == DOOR_LOCK) {
                kosmos_lock(&notify_lock);
                if (notify >= 0 && notify != cap) {
                    kosmos_cap_drop(notify);
                }
                notify = cap;
                kosmos_unlock(&notify_lock);
            } else {
                kosmos_cap_drop(cap);
            }
            in[which].cap_plus_one = 0;
        }

        in[which].tag = d->token;

        if (kosmos_call(smb, &in[which], &back[which]) != 0) {
            memset(&back[which], 0, sizeof back[which]);
            if (d->role == DOOR_KEYS || d->role == DOOR_SSHCLIENT) {
                back[which].length = sizeof(struct key_reply);
                ((struct key_reply *)back[which].data)->error = KEY_ERR_BAD_OP;
            } else if (d->role == DOOR_SSH) {
                back[which].length = sizeof(struct sshkey_reply);
                ((struct sshkey_reply *)back[which].data)->error = SSHKEY_ERR_BAD_OP;
            } else {
                back[which].length = sizeof(struct lock_reply);
                ((struct lock_reply *)back[which].data)->error = LOCK_ERR_BAD_OP;
            }
        }

        memset(in[which].data, 0, sizeof in[which].data);
        (void)kosmos_reply(caller, &back[which]);
        memset(back[which].data, 0, sizeof back[which].data);
    }
}

void keyring_server(long smb_door, long manage_door, long disk_door, long devices_ep,
                    long console_ep, long mail_door, long sharing_door, long vpn_door,
                    long lock_door, long login_door, long ssh_door,
                    long bluetooth_door, long sshclient_door, long irc_door,
                    long wifi_door, long firewall_door, long models_door)
{
    struct sysinfo info;

    firewall = firewall_door;

    smb = smb_door;
    doors[0].ep = manage_door;
    doors[1].ep = mail_door;
    doors[2].ep = sharing_door;
    doors[3].ep = vpn_door;
    doors[4].ep = lock_door;
    doors[5].ep = login_door;
    doors[6].ep = ssh_door;
    doors[7].ep = bluetooth_door;
    doors[8].ep = sshclient_door;
    doors[9].ep = irc_door;
    doors[10].ep = wifi_door;
    doors[11].ep = models_door;
    disk.ep = disk_door;
    devices = devices_ep;
    console = console_ep;

    if (kosmos_sysinfo(&info) == 0 && info.counter_hz != 0) {
        hz = info.counter_hz;
    }

    /* The folder, on a disk made before there was a keyring: made here, the
     * one place it is made (`testing.md` 18.418). */
    disk_ok = disk.ep >= 0;
    if (!disk_ok) {
        file_state = KEY_FILE_NO_DISK;
    }
    if (disk_ok) {
        uint32_t e = diskask(&disk, DISK_OP_MKDIR, "/Keyring", 0, 0, 0, -1, NULL, 0);

        if (e != 0 && (diskask(&disk, DISK_OP_GETATTR, "/Keyring", 0, 0, 0, -1, NULL, 0) != 0
                       || diskask_said(&disk)->node.kind != DISK_KIND_DIR)) {
            tell("there is no disk to save it on; it is empty for now", 0, false, NULL);
            disk_ok = false;
            file_state = KEY_FILE_NO_DISK;
        }
    }

    /* Where the key is: beside the file, or sealed under the password
     * (`start`, above). */
    if (disk_ok) {
        start();
    }

    /* The worker the hash runs on - only where a door can ask for one. */
    if (doors[4].ep >= 0 || doors[5].ep >= 0) {
        make_token(&worker_token, DOORS);

        worker_open = worker_token != 0 && kosmos_thread_start(worker_main, 0) >= 0;
        if (!worker_open) {
            tell("couldn't start the lock's worker; it can't check passwords", 0, false, NULL);
        }
    }

    for (size_t d = 0; d < DOORS; d++) {
        if (doors[d].ep < 0) {
            continue;
        }

        make_token(&doors[d].token, (unsigned)d);

        if (doors[d].token != 0 && kosmos_thread_start(door_main, (unsigned long)d) >= 0) {
            doors[d].open = true;
        } else {
            tell("couldn't open a door: ", 0, false, doors[d].name);
        }
    }

    for (;;) {
        static struct message msg;
        uint64_t sender = 0;

        if (kosmos_receive(smb, &msg, &sender, 0, 0) != 0) {
            return;
        }

        answer(&msg, sender);
    }
}
