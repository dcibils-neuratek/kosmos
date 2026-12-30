/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The readers that need something around them: a disk, a conversation, or
 * Lua. `broken_make` writes the good inputs no other test has.
 */
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

#include "host/kosmos.h"
#include "worlds.h"

#include "lauxlib.h"
#include "lua.h"

#include "../../user/kits/gfx/gfx_draw.h"
#include "../../user/kits/tls/tls_cert.h"
#include "../../user/kits/tls/tls_core.h"
#include "../../user/servers/kfs.h"

static void save(const char *folder, const char *reader, unsigned nth, const void *bytes, size_t n)
{
    char path[512];
    FILE *f;

    snprintf(path, sizeof path, "%s/%s", folder, reader);
    mkdir(path, 0755);
    snprintf(path, sizeof path, "%s/%s/made%u", folder, reader, nth);
    f = fopen(path, "wb");
    if (f == NULL || fwrite(bytes, 1, n, f) != n) perror(path);
    if (f != NULL) fclose(f);
}

/* ---- Kosmos's own disks. An input is the blocks that are not empty, each
 * after its number in two bytes. ---- */

#define BLOCKS 512u

static uint8_t disk_bytes[BLOCKS][KFS_BLOCK];
static struct kfs fs;

static int disk_read(void *ctx, uint32_t block, uint32_t count, void *to)
{
    (void)ctx;
    if (block >= BLOCKS || count > BLOCKS - block) return -1;
    memcpy(to, disk_bytes[block], (size_t)count * KFS_BLOCK);
    return 0;
}

static int disk_write(void *ctx, uint32_t block, uint32_t count, const void *from)
{
    (void)ctx;
    if (block >= BLOCKS || count > BLOCKS - block) return -1;
    memcpy(disk_bytes[block], from, (size_t)count * KFS_BLOCK);
    return 0;
}

static const struct kfs_disk the_disk = { NULL, disk_read, disk_write, 256, NULL };

static void read_file(const struct kfs_super *sb, const struct kfs_inode *node)
{
    static const uint64_t from[] = { 0, 1, 4095, 5000 };
    uint64_t placed;
    uint32_t n;

    for (unsigned i = 0; i < 4; i++) {
        uint8_t *to = broken_malloc(9000);

        if (kfs_read_range(&fs, sb, node, from[i], 9000, to, &placed) == KFS_OK) broken_look(to, placed);
        broken_free(to);
    }

    uint8_t *attrs = broken_malloc(KFS_BLOCK - 4);

    if (kfs_read_attrs(&fs, sb, node, attrs, &n) == KFS_OK) broken_look(attrs, n);
    broken_free(attrs);
}

/* Every file of a folder read, and the names of the first few kept. */
static unsigned read_folder(const struct kfs_super *sb, const char *path, char names[][300], unsigned most)
{
    uint32_t pos = 0, inode, n, number;
    unsigned kept = 0;
    const char *name;
    struct kfs_inode node;

    if (kfs_list(&fs, sb, path, strlen(path)) != KFS_OK) return 0;

    while (kfs_dir_next(&fs, &pos, &inode, &name, &n)) {
        broken_look(name, n);
        if (kept < most) snprintf(names[kept++], 300, "%s%.*s", path, (int)n, name);
        if (kfs_read_inode(&fs, sb, inode, &node) == KFS_OK) read_file(sb, &node);
    }
    for (unsigned i = 0; i < kept; i++) {
        kfs_find(&fs, sb, names[i], strlen(names[i]), &number, &node);
    }
    return kept;
}

static void change(const struct kfs_super *sb, char names[][300], unsigned count)
{
    static uint8_t bytes[20000];
    uint32_t number;
    uint64_t left;

    if (kfs_begin(&fs) != KFS_OK) return;
    kfs_mkdir(&fs, sb, "/New", 4, KFS_NO_TIME);
    kfs_store(&fs, sb, "/New/a", 6, bytes, sizeof bytes, KFS_NO_TIME, &number);
    for (unsigned i = 0; i < count; i++) {
        size_t n = strlen(names[i]);

        if (i % 3 == 0) kfs_store_at(&fs, sb, names[i], n, 3000, bytes, 6000, KFS_NO_TIME, false, false, &number);
        if (i % 3 == 1) kfs_rename(&fs, sb, names[i], n, "/New/moved", 10);
        kfs_unlink(&fs, sb, names[i], n);
    }
    if (kfs_commit(&fs, sb, false) != KFS_OK) kfs_rollback(&fs);
    kfs_free_blocks(&fs, sb, &left);
}

void kfs_disk(const uint8_t *in, size_t n)
{
    char names[2][8][300];
    struct kfs_super sb;
    uint32_t replayed;
    unsigned top, below;

    memset(disk_bytes, 0, sizeof disk_bytes);
    for (size_t at = 0; at + 2 < n; at += 2 + KFS_BLOCK) {
        unsigned block = in[at] | (unsigned)in[at + 1] << 8;
        size_t here = n - at - 2 < KFS_BLOCK ? n - at - 2 : KFS_BLOCK;

        if (block < BLOCKS) memcpy(disk_bytes[block], in + at + 2, here);
    }

    kfs_init(&fs, &the_disk);
    if (kfs_mount(&fs, &sb) != KFS_OK || kfs_recover(&fs, &sb, &replayed) != KFS_OK) return;
    if (sb.version < KFS_VERSION) kfs_upgrade(&fs, &sb);
    top = read_folder(&sb, "/", names[0], 8);
    below = read_folder(&sb, "/Notes/", names[1], 8);
    change(&sb, names[1], below);
    change(&sb, names[0], top);
}

static void make_disk(const char *folder, unsigned nth, bool unfinished)
{
    static uint8_t bytes[30000], out[BLOCKS * (KFS_BLOCK + 2)];
    static const char attrs[] = "a note";
    struct kfs_super sb;
    struct kfs_inode node;
    uint32_t number;
    size_t n = 0;
    char path[40];

    memset(disk_bytes, 0, sizeof disk_bytes);
    memset(bytes, 'k', sizeof bytes);
    kfs_init(&fs, &the_disk);
    kfs_mkfs(&fs, BLOCKS * KFS_PER_BLOCK, KFS_NO_TIME, NULL, &sb);
    kfs_begin(&fs);
    kfs_mkdir(&fs, &sb, "/Notes", 6, KFS_NO_TIME);
    for (int i = 0; i < 6; i++) {
        int len = snprintf(path, sizeof path, i < 4 ? "/Notes/file %d" : "/top %d", i);

        kfs_store(&fs, &sb, path, (size_t)len, bytes, (uint64_t)i * 1500, KFS_NO_TIME, &number);
        if (kfs_read_inode(&fs, &sb, number, &node) == KFS_OK) {
            kfs_write_attrs(&fs, &sb, number, &node, attrs, sizeof attrs);
        }
    }
    kfs_commit(&fs, &sb, unfinished);

    for (unsigned b = 0; b < BLOCKS; b++) {
        bool empty = true;

        for (unsigned i = 0; i < KFS_BLOCK && empty; i++) empty = disk_bytes[b][i] == 0;
        if (empty) continue;
        out[n] = (uint8_t)b;
        out[n + 1] = (uint8_t)(b >> 8);
        memcpy(out + n + 2, disk_bytes[b], KFS_BLOCK);
        n += 2 + KFS_BLOCK;
    }
    save(folder, "kfs_disk", nth, out, n);
}

/* ---- An encrypted connection, from each side. ---- */

uint8_t broken_entropy;

struct wire {
    uint8_t       *b;
    size_t         room, len, at;
};

struct side {
    struct wire *in, *out;
};

static size_t wire_write(void *user, const unsigned char *p, size_t n)
{
    struct wire *w = ((struct side *)user)->out;

    if (w == NULL) return n;
    if (n > w->room - w->len) n = w->room - w->len;
    memcpy(w->b + w->len, p, n);
    w->len += n;
    return n;
}

static size_t wire_read(void *user, unsigned char *p, size_t max)
{
    struct wire *w = ((struct side *)user)->in;
    size_t n = w->len - w->at < max ? w->len - w->at : max;

    memcpy(p, w->b + w->at, n);
    w->at += n;
    return n;
}

static const struct tls_server *identity(void)
{
    static struct tls_server who;
    static bool made;
    unsigned char key[TLS_KEY_BYTES], serial[16], cert[TLS_CERT_MAX];

    if (!made) {
        memset(key, 7, sizeof key);
        memset(serial, 9, sizeof serial);
        tls_core_identity(&who, cert, tls_cert_make(cert, key, "kosmos", 1700000000u, 2600000000u, serial),
                          key, sizeof key);
        made = true;
    }
    return &who;
}

static struct tls_conn conn[2];

static bool client(struct side *s)
{
    struct tls_io io = { s, wire_write, wire_read };
    const char *why;

    broken_entropy = 1;
    return tls_core_open(&conn[0], "kosmos", NULL, NULL, 0, 1, io, &why) == 0;
}

static bool server(struct side *s)
{
    struct tls_io io = { s, wire_write, wire_read };
    const char *why;

    broken_entropy = 2;
    return tls_core_accept(&conn[1], identity(), io, &why) == 0;
}

/* A line said and everything heard, until nothing moves. */
static void use(struct tls_conn *t)
{
    unsigned char *got = broken_malloc(700);
    const char *why;
    int err, certificate;

    for (int i = 0; i < 20 && tls_core_state(t, &why, &err, &certificate) == TLS_OPEN; i++) {
        if (i == 0) {
            tls_core_write(t, "Hello\r\n", 7);
            tls_core_flush(t);
        }

        size_t n = tls_core_read(t, got, 700);

        if (n == 0) break;
        broken_look(got, n);
    }
    broken_free(got);
}

void tls_client(const uint8_t *in, size_t n)
{
    struct wire heard = { (uint8_t *)(uintptr_t)in, n, n, 0 };
    struct side s = { &heard, NULL };
    unsigned char print[32];

    if (client(&s)) {
        use(&conn[0]);
        tls_core_fingerprint(&conn[0], print);
        tls_core_close(&conn[0]);
        tls_core_free(&conn[0]);
    }
}

void tls_server(const uint8_t *in, size_t n)
{
    struct wire heard = { (uint8_t *)(uintptr_t)in, n, n, 0 };
    struct side s = { &heard, NULL };

    if (server(&s)) {
        use(&conn[1]);
        tls_core_close(&conn[1]);
        tls_core_free(&conn[1]);
    }
}

static void make_tls(const char *folder)
{
    static uint8_t up[65536], down[65536];
    static char page[5000];
    struct wire to_server = { up, sizeof up, 0, 0 }, to_client = { down, sizeof down, 0, 0 };
    struct side s = { &to_server, &to_client }, c = { &to_client, &to_server };

    memset(page, 'p', sizeof page);
    if (!client(&c) || !server(&s)) return;
    for (int i = 0; i < 20; i++) {
        tls_core_state(&conn[0], NULL, NULL, NULL);
        tls_core_state(&conn[1], NULL, NULL, NULL);
    }
    printf("tls: the client is %s\n", tls_core_state(&conn[0], NULL, NULL, NULL) == TLS_OPEN ? "open" : "NOT OPEN");
    for (int i = 0; i < 2; i++) {
        tls_core_write(&conn[i], i == 0 ? "Hello\r\n" : page, i == 0 ? 7 : sizeof page);
        tls_core_flush(&conn[i]);
        tls_core_close(&conn[i]);
    }
    for (int i = 0; i < 4; i++) tls_core_state(&conn[i % 2], NULL, NULL, NULL);
    save(folder, "tls_server", 0, up, to_server.len);
    save(folder, "tls_client", 0, down, to_client.len);
    tls_core_free(&conn[0]);
    tls_core_free(&conn[1]);
}

/* ---- What a PDF holds: its operators, and its fonts. ---- */

void kosmos_pdf_kit(lua_State *L);
void kosmos_docfont_open(lua_State *L);

/* The surface a page is drawn on: 200 by 100. */
uint32_t *kosmos_surface_pixels(lua_State *L, int index, unsigned *width, unsigned *height, unsigned *pitch)
{
    *width = 200;
    *height = 100;
    *pitch = 200 * 4;
    return lua_touserdata(L, index);
}

/* The kits in one Lua, kept from one round to the next. */
static lua_State *kits(void)
{
    static lua_State *L;

    if (L == NULL) {
        L = luaL_newstate();
        kosmos_pdf_kit(L);
        lua_getfield(L, -1, "scan");
        lua_setglobal(L, "scan");
        lua_newtable(L);
        kosmos_docfont_open(L);
        lua_getfield(L, -1, "docfont");
        lua_setglobal(L, "docfont");
    }
    lua_settop(L, 0);
    return L;
}

void pdf_page(const uint8_t *in, size_t n)
{
    lua_State *L = kits();
    size_t at = 0;

    while (at < n) {
        size_t before = at;

        lua_getglobal(L, "scan");
        lua_pushinteger(L, (lua_Integer)(uintptr_t)in);
        lua_pushinteger(L, (lua_Integer)n);
        lua_pushinteger(L, (lua_Integer)at);
        if (lua_pcall(L, 3, 3, 0) != LUA_OK) break;
        at = (size_t)lua_tointeger(L, -1);
        lua_settop(L, 0);
        if (at <= before) break;
    }
}

void pdf_font(const uint8_t *in, size_t n)
{
    static const int sizes[] = { 12, 256 };
    lua_State *L = kits();
    uint32_t *page = broken_room(200 * 100 * 4);

    for (unsigned i = 0; i < 2; i++) {
        uint8_t *copy = broken_malloc(n + 22);

        memcpy(copy, in, n);
        lua_settop(L, 0);
        lua_getglobal(L, "docfont");
        lua_pushinteger(L, (lua_Integer)(uintptr_t)copy);
        lua_pushinteger(L, (lua_Integer)n);
        lua_pushinteger(L, (lua_Integer)n + 22);
        lua_pushinteger(L, sizes[i]);
        if (lua_pcall(L, 4, 1, 0) == LUA_OK) {
            lua_getfield(L, 1, "draw");
            lua_pushvalue(L, 1);
            lua_pushlightuserdata(L, page);
            lua_pushinteger(L, 0x112233);
            lua_newtable(L);
            for (int g = 0; g < 26; g++) {
                static const int odd[] = { 300, 65535, 65536, -1, 2147483647, 1000 };

                lua_pushinteger(L, g < 20 ? g : odd[g - 20]);
                lua_rawseti(L, -2, g * 3 + 1);
                lua_pushinteger(L, g * 9);
                lua_rawseti(L, -2, g * 3 + 2);
                lua_pushinteger(L, 50);
                lua_rawseti(L, -2, g * 3 + 3);
            }
            lua_pcall(L, 4, 1, 0);
            lua_settop(L, 1);
            lua_getfield(L, 1, "free");
            lua_pushvalue(L, 1);
            lua_pcall(L, 1, 0, 0);
        }
        lua_settop(L, 0);
        broken_free(copy);
    }
}

void broken_make(const char *folder)
{
    const uint8_t *talk;
    size_t length = net_make(&talk);

    save(folder, "net_stack", 0, talk, length);
    make_disk(folder, 0, false);
    make_disk(folder, 1, true);
    make_tls(folder);
}
