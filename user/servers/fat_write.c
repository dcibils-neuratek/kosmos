/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * FAT16, FAT32 and exFAT written: their clusters, their bytes, and the
 * operations. `fat_write.h` says what for and in which order. The sections named
 * are Microsoft's FAT32 File System Specification 1.03's and its exFAT file
 * system specification's.
 */

#include <string.h>

#include "fat_entries.h"
#include "../include/bytes.h"

#define END_OF_CHAIN 0xFFFFFFFFu

static bool is_exfat(const struct fat_writer *w)
{
    return w->v->kind == FAT_EX;
}

/* ------------------------------------------------------------- the table */

/* The table's changed sectors written, to every copy of it, and exFAT's bitmap. */
static enum fat_wrote table_flush(struct fat_writer *w)
{
    const struct fat_volume *v = w->v;
    uint32_t from = w->dirty_from, count = w->dirty_to - w->dirty_from;

    for (uint32_t copy = 0; count > 0u && copy < v->fats; copy++) {
        if (!w->disk.write(w->disk.ctx,
                           (uint64_t)w->window + copy * v->fat_sectors + from, count,
                           w->table + (size_t)from * v->bytes_per_sector)) {
            return FAT_WROTE_DEVICE;
        }
    }

    w->dirty_from = w->dirty_to = 0u;

    if (w->bits_dirty && !w->disk.write(w->disk.ctx, w->bits_sector, 1u, w->bitmap)) {
        return FAT_WROTE_DEVICE;
    }

    w->bits_dirty = false;
    return FAT_WROTE;
}

/* `cluster`'s entry in the table, read in if it is not held. */
static enum fat_wrote table_at(struct fat_writer *w, uint32_t cluster, uint8_t **at,
                               uint32_t *held)
{
    const struct fat_volume *v = w->v;
    uint32_t room = FAT_TABLE_WINDOW / v->bytes_per_sector;
    uint32_t sector, offset;

    if (!fat_entry_place(v, cluster, &sector, &offset)) {
        return FAT_WROTE_DAMAGED;
    }

    if (w->window_sectors == 0u || sector < w->window
        || sector >= w->window + w->window_sectors) {
        uint32_t first = (sector - v->reserved_sectors) / room * room;
        uint32_t count = v->fat_sectors - first;

        TRY(table_flush(w));
        w->window_sectors = 0u;
        count = count < room ? count : room;

        if (!w->disk.read(w->disk.ctx, v->reserved_sectors + first, count, w->table)) {
            return FAT_WROTE_DEVICE;
        }

        w->window = v->reserved_sectors + first;
        w->window_sectors = count;
    }

    *held = sector - w->window;
    *at = w->table + (size_t)*held * v->bytes_per_sector + offset;
    return FAT_WROTE;
}

static enum fat_wrote table_get(struct fat_writer *w, uint32_t cluster,
                                enum fat_link *link, uint32_t *next)
{
    uint8_t *at;
    uint32_t held;

    TRY(table_at(w, cluster, &at, &held));
    *link = fat_link_at(w->v, at, next);
    return FAT_WROTE;
}

/* `cluster`'s entry set to `value`. FAT32's top four bits are kept: "all FAT
 * implementations must preserve the current value of the high 4 bits". */
static enum fat_wrote table_set(struct fat_writer *w, uint32_t cluster, uint32_t value)
{
    uint8_t *at;
    uint32_t held;

    TRY(table_at(w, cluster, &at, &held));

    if (is_exfat(w)) {
        put_le32(at, value);
    } else if (w->v->kind == FAT_32) {
        put_le32(at, (get_le32(at) & 0xF0000000u) | (value & 0x0FFFFFFFu));
    } else {
        put_le16(at, (uint16_t)value);
    }

    if (w->dirty_from == w->dirty_to) {
        w->dirty_from = held;
        w->dirty_to = held + 1u;
    } else {
        w->dirty_from = held < w->dirty_from ? held : w->dirty_from;
        w->dirty_to = held + 1u > w->dirty_to ? held + 1u : w->dirty_to;
    }

    return FAT_WROTE;
}

/* The cluster after `cluster` in the chain `c`, or 0 at its end. */
static enum fat_wrote chain_next(struct fat_writer *w, const struct fat_chain *c,
                                 uint32_t cluster, uint32_t *next)
{
    enum fat_link link;

    if (c->run != 0u) {
        *next = cluster + 1u - c->first < c->run ? cluster + 1u : 0u;
        return FAT_WROTE;
    }

    TRY(table_get(w, cluster, &link, next));

    if (link == FAT_LINK_END) {
        *next = 0u;
    } else if (link != FAT_LINK_NEXT) {
        return FAT_WROTE_DAMAGED;
    }

    return FAT_WROTE;
}

/* The chain's cluster number `index`, from the one `walk` last reached when it
 * is on the way. 0 past the chain's end. */
static enum fat_wrote chain_at(struct fat_writer *w, const struct fat_chain *c,
                               struct fat_walk *walk, uint32_t index, uint32_t *out)
{
    if (c->run != 0u) {
        *out = index < c->run ? c->first + index : 0u;
        return FAT_WROTE;
    }

    if (walk->first != c->first || index < walk->index) {
        walk->first = walk->cluster = c->first;
        walk->index = 0u;
    }

    while (walk->index < index) {
        uint32_t next;

        TRY(chain_next(w, c, walk->cluster, &next));

        if (next == 0u) {
            *out = 0u;
            return FAT_WROTE;
        }
        walk->cluster = next;
        walk->index++;
    }

    *out = walk->cluster;
    return FAT_WROTE;
}

/* exFAT's bitmap has a bit for each cluster, 1 while it is in use. `*byte` is
 * `cluster`'s, its sector read in. */
static enum fat_wrote bitmap_at(struct fat_writer *w, uint32_t cluster, uint8_t **byte)
{
    const struct fat_volume *v = w->v;
    uint32_t at = (cluster - 2u) / 8u, in = at % v->cluster_bytes, c;
    uint64_t sector;

    TRY(chain_at(w, &w->bits, &w->bits_walk, at / v->cluster_bytes, &c));

    if (c == 0u) {
        return FAT_WROTE_DAMAGED;
    }

    sector = fat_cluster_sector(v, c) + in / v->bytes_per_sector;

    if (sector != w->bits_sector) {
        TRY(table_flush(w));
        w->bits_sector = 0u;

        if (!w->disk.read(w->disk.ctx, sector, 1u, w->bitmap)) {
            return FAT_WROTE_DEVICE;
        }
        w->bits_sector = sector;
    }

    *byte = w->bitmap + in % v->bytes_per_sector;
    return FAT_WROTE;
}

/* The chain's clusters given back. */
static enum fat_wrote chain_free(struct fat_writer *w, struct fat_chain c)
{
    uint32_t cluster = c.first;

    memset(&w->file_walk, 0, sizeof w->file_walk);
    memset(&w->dir_walk, 0, sizeof w->dir_walk);

    for (uint32_t steps = 0; cluster != 0u; steps++) {
        uint32_t next;

        if (steps > w->v->clusters) {
            return FAT_WROTE_DAMAGED;
        }

        TRY(chain_next(w, &c, cluster, &next));

        if (is_exfat(w)) {
            uint8_t *byte;

            TRY(bitmap_at(w, cluster, &byte));
            *byte &= (uint8_t)~(1u << (cluster - 2u) % 8u);
            w->bits_dirty = true;
        } else {
            TRY(table_set(w, cluster, 0u));
        }

        w->taken--;
        w->next_free = cluster < w->next_free ? cluster : w->next_free;
        cluster = next;
    }

    return table_flush(w);
}

/* Whether `cluster` is free. When `*full` comes back true, so are the seven
 * after it in use. */
static enum fat_wrote cluster_free(struct fat_writer *w, uint32_t cluster, bool *free,
                                   bool *full)
{
    enum fat_link link;
    uint32_t next;
    uint8_t *byte;

    *full = false;

    if (!is_exfat(w)) {
        TRY(table_get(w, cluster, &link, &next));
        *free = link == FAT_LINK_FREE;
        return FAT_WROTE;
    }

    TRY(bitmap_at(w, cluster, &byte));
    *free = (*byte >> (cluster - 2u) % 8u & 1u) == 0u;
    *full = *byte == 0xFFu && (cluster - 2u) % 8u == 0u;
    return FAT_WROTE;
}

/* A free cluster, marked as the end of a chain. */
static enum fat_wrote cluster_take(struct fat_writer *w, uint32_t *out)
{
    uint32_t last = w->v->clusters + 1u;
    uint32_t c = w->next_free;

    for (uint32_t tried = 0; tried < w->v->clusters; ) {
        bool free, full;

        if (c < 2u || c > last) {
            c = 2u;
        }

        TRY(cluster_free(w, c, &free, &full));

        if (free) {
            TRY(table_set(w, c, END_OF_CHAIN));

            if (is_exfat(w)) {
                uint8_t *byte;

                TRY(bitmap_at(w, c, &byte));
                *byte |= (uint8_t)(1u << (c - 2u) % 8u);
                w->bits_dirty = true;
            }

            w->next_free = c + 1u;
            w->taken++;
            *out = c;
            return FAT_WROTE;
        }

        c += full ? 8u : 1u;
        tried += full ? 8u : 1u;
    }

    return FAT_WROTE_FULL;
}

/* A chain of `count` new clusters, joined to nothing. When there are not
 * enough, what was taken is given back. */
static enum fat_wrote chain_take(struct fat_writer *w, uint32_t count, uint32_t *first)
{
    uint32_t last = 0u;

    *first = 0u;

    for (uint32_t i = 0; i < count; i++) {
        uint32_t c;
        enum fat_wrote r = cluster_take(w, &c);

        if (r == FAT_WROTE && last != 0u) {
            r = table_set(w, last, c);
        }

        if (r != FAT_WROTE) {
            if (*first != 0u && r == FAT_WROTE_FULL) {
                TRY(chain_free(w, (struct fat_chain){ *first, 0u }));
            }
            *first = 0u;
            return r;
        }

        *first = *first != 0u ? *first : c;
        last = c;
    }

    return FAT_WROTE;
}

/* A chain of clusters in a row written into the table, before one is added to it. */
static enum fat_wrote chain_link(struct fat_writer *w, struct fat_chain *c)
{
    for (uint32_t i = 0; i < c->run; i++) {
        TRY(table_set(w, c->first + i, i + 1u < c->run ? c->first + i + 1u : END_OF_CHAIN));
    }

    c->run = 0u;
    return FAT_WROTE;
}

/* ------------------------------------------------------------ a folder */

struct fat_folder fat_folder_of(const struct fat_volume *v, const struct fat_place *place,
                                const struct fat_dirent *e)
{
    struct fat_folder f = { .at.first = e->first_cluster, .size = e->size, .place = *place };

    if (e->contiguous) {
        f.at.run = (uint32_t)((e->size + v->cluster_bytes - 1u) / v->cluster_bytes);
    }

    return f;
}

static bool fixed_root(const struct fat_writer *w, const struct fat_chain *dir)
{
    return dir->first == 0u && w->v->kind == FAT_16;
}

/* `dir`, or the root's own chain. */
static struct fat_chain dir_chain(const struct fat_writer *w, const struct fat_chain *dir)
{
    return dir->first != 0u ? *dir : (struct fat_chain){ w->v->root_cluster, 0u };
}

enum fat_wrote fat_dir_at(struct fat_writer *w, const struct fat_chain *dir,
                          uint32_t index, uint8_t **at)
{
    const struct fat_volume *v = w->v;
    uint32_t bytes = index * ENTRY;
    uint64_t sector;

    *at = NULL;

    if (fixed_root(w, dir)) {
        if (index >= v->root_entries) {
            return FAT_WROTE;
        }
        sector = fat_root_sector(v) + bytes / v->bytes_per_sector;
    } else {
        struct fat_chain c = dir_chain(w, dir);
        uint32_t cluster;

        if (index >= w->entries->most) {
            return FAT_WROTE;
        }

        TRY(chain_at(w, &c, &w->dir_walk, bytes / v->cluster_bytes, &cluster));

        if (cluster == 0u) {
            return FAT_WROTE;
        }

        sector = fat_cluster_sector(v, cluster)
               + bytes % v->cluster_bytes / v->bytes_per_sector;
    }

    if (w->dir_sector != sector) {
        w->dir_sector = 0u;

        if (!w->disk.read(w->disk.ctx, sector, 1u, w->dir)) {
            return FAT_WROTE_DEVICE;
        }
        w->dir_sector = sector;
    }

    *at = w->dir + bytes % v->bytes_per_sector;
    return FAT_WROTE;
}

enum fat_wrote fat_dir_put(struct fat_writer *w)
{
    return w->disk.write(w->disk.ctx, w->dir_sector, 1u, w->dir) ? FAT_WROTE
                                                                 : FAT_WROTE_DEVICE;
}

bool fat_dir_sector_ends(const struct fat_writer *w, uint32_t index)
{
    return (index + 1u) * ENTRY % w->v->bytes_per_sector == 0u;
}

/* A cluster of zeros. */
static enum fat_wrote cluster_clear(struct fat_writer *w, uint32_t cluster)
{
    memset(w->dir, 0, sizeof w->dir);
    w->dir_sector = 0u;

    for (uint32_t i = 0; i < w->v->sectors_per_cluster; i++) {
        if (!w->disk.write(w->disk.ctx, fat_cluster_sector(w->v, cluster) + i, 1u, w->dir)) {
            return FAT_WROTE_DEVICE;
        }
    }

    return FAT_WROTE;
}

/* One cluster of free entries at the folder's end. */
static enum fat_wrote dir_grow(struct fat_writer *w, struct fat_folder *dir)
{
    struct fat_chain c = dir_chain(w, &dir->at);
    uint32_t last = c.first, next, fresh;

    if (fixed_root(w, &dir->at)) {
        return FAT_WROTE_FULL;
    }

    for (;;) {
        TRY(chain_next(w, &c, last, &next));

        if (next == 0u) {
            break;
        }
        last = next;
    }

    TRY(chain_take(w, 1u, &fresh));
    TRY(cluster_clear(w, fresh));
    TRY(table_flush(w));
    TRY(chain_link(w, &c));
    TRY(table_set(w, last, fresh));
    TRY(table_flush(w));

    if (dir->at.first != 0u) {
        struct fat_dirent e = { .first_cluster = c.first, .directory = true };

        dir->at = c;
        dir->size += w->v->cluster_bytes;
        e.size = e.valid_size = dir->size;

        if (is_exfat(w)) {
            TRY(w->entries->update(w, &dir->place, &e));
        }
    }

    return FAT_WROTE;
}

void fat_look_count(struct fat_look *l, uint32_t index, bool free, bool end)
{
    if (end) {
        l->end = index;
    }

    if (!free) {
        l->run = 0u;
        return;
    }

    if (l->run == 0u && !l->roomy) {
        l->free_at = index;
    }
    l->run++;
    l->roomy = l->roomy || l->run >= l->room;
}

enum fat_wrote fat_dir_ready(struct fat_writer *w, struct fat_folder *dir,
                             const struct fat_look *l, uint32_t count)
{
    uint8_t *at;

    if (l->free_at + count > w->entries->most) {
        return FAT_WROTE_FULL;
    }

    for (;;) {
        TRY(fat_dir_at(w, &dir->at, l->free_at + count - 1u, &at));

        if (at != NULL) {
            break;
        }
        TRY(dir_grow(w, dir));
    }

    /* The end moves past the set: what is there has never been read. */
    if (l->free_at + count > l->end) {
        TRY(fat_dir_at(w, &dir->at, l->free_at + count, &at));

        if (at != NULL && at[0] != 0u) {
            at[0] = 0u;
            TRY(fat_dir_put(w));
        }
    }

    return FAT_WROTE;
}

/* The set at `place` marked free, its last entry first. */
static enum fat_wrote set_drop(struct fat_writer *w, const struct fat_place *place)
{
    for (uint32_t i = place->count; i-- > 0u; ) {
        uint32_t index = place->first + i;
        uint8_t *at;

        TRY(fat_dir_at(w, &place->dir, index, &at));

        if (at == NULL) {
            return FAT_WROTE_DAMAGED;
        }
        at[0] = is_exfat(w) ? at[0] & 0x7Fu : 0xE5u;    /* InUse, 6.2.1.4 */

        if (i == 0u || index * ENTRY % w->v->bytes_per_sector == 0u) {
            TRY(fat_dir_put(w));
        }
    }

    return FAT_WROTE;
}

/* ------------------------------------------------------------- a name */

/* One UTF-8 character as a code point. Returns its bytes, or 0 for bytes that
 * are not UTF-8. */
static unsigned from_utf8(const char *text, uint32_t *out)
{
    const uint8_t *s = (const uint8_t *)text;
    unsigned n = s[0] < 0x80u ? 1u : (s[0] & 0xE0u) == 0xC0u ? 2u
               : (s[0] & 0xF0u) == 0xE0u ? 3u : (s[0] & 0xF8u) == 0xF0u ? 4u : 0u;
    static const uint32_t least[5] = { 0u, 0u, 0x80u, 0x800u, 0x10000u };
    uint32_t c;

    if (n == 0u) {
        return 0u;
    }

    c = n == 1u ? s[0] : s[0] & (0x7Fu >> n);

    for (unsigned i = 1; i < n; i++) {
        if ((s[i] & 0xC0u) != 0x80u) {
            return 0u;
        }
        c = c << 6 | (s[i] & 0x3Fu);
    }

    if (c < least[n] || c > 0x10FFFFu || (c >= 0xD800u && c < 0xE000u)) {
        return 0u;
    }

    *out = c;
    return n;
}

unsigned fat_name_units(const char *name, uint16_t *units)
{
    size_t bytes = strlen(name);
    unsigned length = 0u;

    /* Windows drops a space or a dot at the end, and could not open it. */
    if (bytes == 0u || name[bytes - 1u] == '.' || name[bytes - 1u] == ' ') {
        return 0u;
    }

    while (*name != '\0') {
        uint32_t c;
        unsigned n = from_utf8(name, &c);

        if (n == 0u || c < 0x20u || c == 0x7Fu
            || (c < 0x80u && strchr("\\/:*?\"<>|", (int)c) != NULL)
            || length + (c >= 0x10000u ? 2u : 1u) > 255u) {
            return 0u;
        }

        if (c >= 0x10000u) {
            units[length++] = (uint16_t)(0xD800u + ((c - 0x10000u) >> 10));
            c = 0xDC00u + ((c - 0x10000u) & 0x3FFu);
        }

        units[length++] = (uint16_t)c;
        name += n;
    }

    return length;
}

/* ------------------------------------------------------- the operations */

/* The volume's own chain `c` read a sector at a time into `w->dir`. */
static enum fat_wrote own_sector(struct fat_writer *w, const struct fat_chain *c,
                                 struct fat_walk *walk, uint32_t sector)
{
    uint32_t each = w->v->sectors_per_cluster, cluster;

    TRY(chain_at(w, c, walk, sector / each, &cluster));
    w->dir_sector = 0u;

    if (cluster == 0u) {
        return FAT_WROTE_DAMAGED;
    }

    return w->disk.read(w->disk.ctx, fat_cluster_sector(w->v, cluster) + sector % each, 1u,
                        w->dir) ? FAT_WROTE : FAT_WROTE_DEVICE;
}

/* The up-case table at `c`: a unit for each character in order, or 0xFFFF and
 * how many characters are their own capitals (7.2.5.1). */
static enum fat_wrote upper_read(struct fat_writer *w, const struct fat_chain *c,
                                 uint64_t bytes)
{
    struct fat_walk walk = { 0 };
    uint32_t each = w->v->bytes_per_sector, character = 0u;
    bool skip = false;

    for (uint32_t i = 0; i < 65536u; i++) {
        w->upper[i] = (uint16_t)i;
    }

    for (uint32_t at = 0; at + 2u <= bytes && character < 65536u; at += 2u) {
        uint16_t unit;

        if (at % each == 0u) {
            TRY(own_sector(w, c, &walk, at / each));
        }
        unit = get_le16(w->dir + at % each);

        if (skip) {
            character += unit;
            skip = false;
        } else if (unit == 0xFFFFu) {
            skip = true;
        } else {
            w->upper[character++] = unit;
        }
    }

    return FAT_WROTE;
}

/* exFAT's bitmap and up-case table, found in the root (7.1, 7.2). */
static enum fat_wrote root_read(struct fat_writer *w)
{
    static const struct fat_chain root;
    struct fat_chain upper = { 0u, 0u };
    uint64_t upper_bytes = 0u;

    for (uint32_t i = 0; ; i++) {
        uint8_t *at;

        TRY(fat_dir_at(w, &root, i, &at));

        if (at == NULL || at[0] == 0u) {
            break;
        }

        if (at[0] == 0x81u && (at[1] & 1u) == 0u) {
            w->bits.first = get_le32(at + 20);
        } else if (at[0] == 0x82u) {
            upper.first = get_le32(at + 20);
            upper_bytes = get_le64(at + 24);
        }
    }

    if (w->bits.first == 0u || upper.first == 0u) {
        return FAT_WROTE_DAMAGED;
    }

    return upper_read(w, &upper, upper_bytes);
}

/* FAT32's FSInfo sector in `w->dir`. `*sector` is 0 when there is none. */
static enum fat_wrote info_read(struct fat_writer *w, uint32_t *sector)
{
    *sector = 0u;

    if (w->v->kind != FAT_32) {
        return FAT_WROTE;
    }

    w->dir_sector = 0u;

    if (!w->disk.read(w->disk.ctx, 0u, 1u, w->dir)) {
        return FAT_WROTE_DEVICE;
    }

    *sector = get_le16(w->dir + 48);                    /* BPB_FSInfo */

    if (*sector == 0u || *sector >= w->v->reserved_sectors) {
        *sector = 0u;
        return FAT_WROTE;
    }

    if (!w->disk.read(w->disk.ctx, *sector, 1u, w->dir)) {
        return FAT_WROTE_DEVICE;
    }

    /* FSI_LeadSig and FSI_StrucSig. */
    if (get_le32(w->dir) != 0x41615252u || get_le32(w->dir + 484) != 0x61417272u) {
        *sector = 0u;
    }

    return FAT_WROTE;
}

enum fat_wrote fat_writer_begin(struct fat_writer *w, const struct fat_volume *v,
                                const struct fat_disk *disk)
{
    uint32_t info;

    memset(w, 0, sizeof *w);
    w->v = v;
    w->disk = *disk;
    w->entries = v->kind == FAT_EX ? &fat_entries_exfat : &fat_entries_fat;
    w->next_free = 2u;

    if (is_exfat(w)) {
        return root_read(w);
    }

    TRY(info_read(w, &info));

    if (info != 0u) {
        w->next_free = get_le32(w->dir + 492);          /* FSI_Nxt_Free */
    }

    return FAT_WROTE;
}

enum fat_wrote fat_write_find(struct fat_writer *w, struct fat_folder *dir,
                              const char *name, struct fat_place *place,
                              struct fat_dirent *out)
{
    struct fat_look l = { .name = name };

    TRY(w->entries->look(w, &dir->at, &l));

    if (!l.found) {
        return FAT_WROTE_PLACE;
    }

    *place = l.place;
    *out = l.entry;
    return FAT_WROTE;
}

/* A new folder's dot entries, which FAT has and exFAT does not. */
static enum fat_wrote dots_write(struct fat_writer *w, uint32_t parent, uint32_t cluster)
{
    uint32_t points[2] = { cluster, parent };

    memset(w->dir, 0, sizeof w->dir);
    w->dir_sector = fat_cluster_sector(w->v, cluster);

    for (unsigned i = 0; i < 2u; i++) {
        uint8_t *e = w->dir + i * ENTRY;

        memset(e, ' ', 11u);
        memset(e, '.', i + 1u);
        e[11] = FAT_ATTR_DIRECTORY;
        put_le16(e + 22, w->time);
        put_le16(e + 24, w->date);
        put_le16(e + 26, (uint16_t)points[i]);
        put_le16(e + 20, w->v->kind == FAT_32 ? (uint16_t)(points[i] >> 16) : 0u);
    }

    return fat_dir_put(w);
}

enum fat_wrote fat_write_make(struct fat_writer *w, struct fat_folder *dir,
                              const char *name, bool directory, struct fat_place *place,
                              struct fat_dirent *out)
{
    enum fat_wrote r;

    memset(out, 0, sizeof *out);
    out->attributes = directory ? FAT_ATTR_DIRECTORY : FAT_ATTR_ARCHIVE;
    out->directory = directory;

    if (directory) {
        TRY(chain_take(w, 1u, &out->first_cluster));
        TRY(cluster_clear(w, out->first_cluster));

        if (is_exfat(w)) {
            out->size = out->valid_size = w->v->cluster_bytes;
        } else {
            TRY(dots_write(w, dir->at.first, out->first_cluster));
        }
        TRY(table_flush(w));
    }

    r = w->entries->add(w, dir, name, out, NULL, NULL, place);

    if (r != FAT_WROTE && r != FAT_WROTE_DEVICE) {
        TRY(chain_free(w, (struct fat_chain){ out->first_cluster, 0u }));
    }

    return r;
}

/* A file's clusters, `have` of them. */
static struct fat_chain file_chain(const struct fat_dirent *e, uint32_t have)
{
    return (struct fat_chain){ e->first_cluster, e->contiguous ? have : 0u };
}

/*
 * `length` bytes from `skip` bytes into the cluster `cluster` of `c`. Clusters that
 * follow each other are written at once. A sector only partly covered is read
 * first.
 */
static enum fat_wrote chain_write(struct fat_writer *w, const struct fat_chain *c,
                                  uint32_t cluster, uint32_t skip,
                                  const uint8_t *bytes, uint32_t length)
{
    const struct fat_volume *v = w->v;
    uint32_t size = v->bytes_per_sector;

    while (length > 0u) {
        uint32_t last = cluster, next = 0u;
        uint64_t room = v->cluster_bytes;
        uint64_t sector;

        while (room - skip < length) {
            TRY(chain_next(w, c, last, &next));

            if (next != last + 1u) {
                break;
            }
            last = next;
            room += v->cluster_bytes;
        }

        sector = fat_cluster_sector(v, cluster) + skip / size;
        room -= skip;
        room = room < length ? room : length;
        length -= (uint32_t)room;
        skip %= size;

        while (room > 0u) {
            uint32_t n = size - skip;

            if (skip == 0u && room >= size) {
                n = (uint32_t)room / size;

                if (!w->disk.write(w->disk.ctx, sector, n, bytes)) {
                    return FAT_WROTE_DEVICE;
                }
                sector += n;
                n *= size;
            } else {
                n = n < room ? n : (uint32_t)room;
                w->dir_sector = 0u;

                if (!w->disk.read(w->disk.ctx, sector, 1u, w->dir)) {
                    return FAT_WROTE_DEVICE;
                }
                memcpy(w->dir + skip, bytes, n);

                if (!w->disk.write(w->disk.ctx, sector, 1u, w->dir)) {
                    return FAT_WROTE_DEVICE;
                }
                sector++;
                skip = 0u;
            }

            bytes += n;
            room -= n;
        }

        if (length > 0u) {
            if (next == 0u) {
                return FAT_WROTE_DAMAGED;
            }
            cluster = next;
        }
    }

    return FAT_WROTE;
}

/* `length` bytes at `at` of a file's clusters `c`, or zeros when `bytes` is
 * NULL. */
static enum fat_wrote file_write(struct fat_writer *w, const struct fat_chain *c,
                                 uint64_t at, const uint8_t *bytes, uint64_t length)
{
    static const uint8_t zeros[4096];
    uint32_t each = w->v->cluster_bytes;

    while (length > 0u) {
        uint32_t n = bytes != NULL || length < sizeof zeros ? (uint32_t)length
                                                            : (uint32_t)sizeof zeros;
        uint32_t cluster;

        TRY(chain_at(w, c, &w->file_walk, (uint32_t)(at / each), &cluster));

        if (cluster == 0u) {
            return FAT_WROTE_DAMAGED;
        }

        TRY(chain_write(w, c, cluster, (uint32_t)(at % each), bytes != NULL ? bytes : zeros, n));
        at += n;
        length -= n;
    }

    return FAT_WROTE;
}

enum fat_wrote fat_write_bytes(struct fat_writer *w, const struct fat_place *place,
                               struct fat_dirent *e, uint64_t at,
                               const uint8_t *bytes, uint32_t length)
{
    uint32_t each = w->v->cluster_bytes;
    uint64_t end = at + length, room;
    uint32_t have, need;
    struct fat_chain c;

    if (at > e->size) {
        return FAT_WROTE_PLACE;
    }

    if (end > 0xFFFFFFFFu && !is_exfat(w)) {
        return FAT_WROTE_TOO_BIG;
    }

    if (length == 0u) {
        return FAT_WROTE;
    }

    have = (uint32_t)((e->size + each - 1u) / each);
    need = (uint32_t)((end + each - 1u) / each);
    room = (uint64_t)have * each - at;
    c = file_chain(e, have);

    /* exFAT's bytes past ValidDataLength read as zeros, and must be zeros once
     * there is something after them. */
    if (e->valid_size < at) {
        TRY(file_write(w, &c, e->valid_size, NULL, at - e->valid_size));
    }

    /* The part inside the clusters the file has. */
    if (room > 0u) {
        uint32_t n = room < length ? (uint32_t)room : length;

        TRY(file_write(w, &c, at, bytes, n));
        bytes += n;
        length -= n;
    }

    /* The rest, in a new chain that joins the file once its bytes are there. */
    if (need > have) {
        struct fat_chain fresh = { 0u, 0u };
        uint32_t tail = 0u, beyond = 0u;

        if (have > 0u) {
            TRY(chain_at(w, &c, &w->file_walk, have - 1u, &tail));

            if (tail == 0u) {
                return FAT_WROTE_DAMAGED;
            }
        }

        TRY(chain_take(w, need - have, &fresh.first));
        TRY(chain_write(w, &fresh, fresh.first, 0u, bytes, length));
        TRY(table_flush(w));

        if (tail != 0u) {
            /* A chain longer than its file, left by a write cut short. */
            TRY(chain_next(w, &c, tail, &beyond));
            TRY(chain_link(w, &c));
            TRY(table_set(w, tail, fresh.first));
            TRY(table_flush(w));
            TRY(chain_free(w, (struct fat_chain){ beyond, 0u }));
            e->contiguous = false;
        } else {
            e->first_cluster = fresh.first;
        }
    }

    e->size = end > e->size ? end : e->size;
    e->valid_size = end > e->valid_size ? end : e->valid_size;
    return w->entries->update(w, place, e);
}

/* The clusters of the file or folder `e`. */
static struct fat_chain whole_chain(const struct fat_writer *w, const struct fat_dirent *e)
{
    return file_chain(e, (uint32_t)((e->size + w->v->cluster_bytes - 1u)
                                    / w->v->cluster_bytes));
}

enum fat_wrote fat_write_replace(struct fat_writer *w, const struct fat_place *place,
                                 struct fat_dirent *e, const uint8_t *bytes,
                                 uint32_t length)
{
    struct fat_chain old = whole_chain(w, e);

    e->first_cluster = 0u;
    e->size = e->valid_size = 0u;
    e->contiguous = false;

    if (length == 0u) {
        TRY(w->entries->update(w, place, e));
    } else {
        TRY(fat_write_bytes(w, place, e, 0u, bytes, length));
    }

    return chain_free(w, old);
}

enum fat_wrote fat_write_rename(struct fat_writer *w, const struct fat_place *place,
                                const struct fat_dirent *e, struct fat_folder *to,
                                const char *name)
{
    struct fat_place made;
    uint8_t main[ENTRY], *at;

    TRY(fat_dir_at(w, &place->dir, place->first + w->entries->main(place->count), &at));

    if (at == NULL) {
        return FAT_WROTE_DAMAGED;
    }

    memcpy(main, at, ENTRY);
    TRY(w->entries->add(w, to, name, e, main, place, &made));

    /* A folder's `..`, which only FAT has. */
    if (e->directory && !is_exfat(w) && to->at.first != place->dir.first) {
        struct fat_chain c = whole_chain(w, e);

        TRY(fat_dir_at(w, &c, 1u, &at));

        if (at == NULL) {
            return FAT_WROTE_DAMAGED;
        }
        put_le16(at + 26, (uint16_t)to->at.first);
        put_le16(at + 20, w->v->kind == FAT_32 ? (uint16_t)(to->at.first >> 16) : 0u);
        TRY(fat_dir_put(w));
    }

    return set_drop(w, place);
}

enum fat_wrote fat_write_remove(struct fat_writer *w, const struct fat_place *place,
                                const struct fat_dirent *e)
{
    struct fat_chain c = whole_chain(w, e);

    if (e->directory) {
        struct fat_look l = { 0 };

        TRY(w->entries->look(w, &c, &l));

        if (l.entries > 0u) {
            return FAT_WROTE_NOT_EMPTY;
        }
    }

    TRY(set_drop(w, place));
    return chain_free(w, c);
}

/* ------------------------------------------------- put away, or in use */

enum fat_wrote fat_write_mark(struct fat_writer *w, bool clean, uint32_t free)
{
    const struct fat_volume *v = w->v;
    uint32_t info = 0u, sector, offset;
    uint8_t *at, bit;

    if (clean) {
        TRY(info_read(w, &info));
    }

    if (info != 0u) {
        put_le32(w->dir + 488, free);                   /* FSI_Free_Count */
        put_le32(w->dir + 492, w->next_free <= v->clusters + 1u ? w->next_free : 2u);

        if (!w->disk.write(w->disk.ctx, info, 1u, w->dir)) {
            return FAT_WROTE_DEVICE;
        }
    }

    fat_mark_place(v, &sector, &offset, &bit);

    if (is_exfat(w)) {
        w->dir_sector = 0u;

        if (!w->disk.read(w->disk.ctx, sector, 1u, w->dir)) {
            return FAT_WROTE_DEVICE;
        }
        w->dir[offset] = clean ? w->dir[offset] & (uint8_t)~bit : w->dir[offset] | bit;

        /* PercentInUse, 3.1.18. The boot checksum leaves both out. */
        if (clean) {
            w->dir[112] = free > v->clusters ? 0xFFu
                : (uint8_t)((uint64_t)(v->clusters - free) * 100u / v->clusters);
        }
        return w->disk.write(w->disk.ctx, sector, 1u, w->dir) ? FAT_WROTE : FAT_WROTE_DEVICE;
    }

    /* The mark is in the table's first sector, with cluster 2's entry. */
    TRY(table_at(w, 2u, &at, &sector));
    w->table[offset] = clean ? w->table[offset] | bit : w->table[offset] & (uint8_t)~bit;

    if (w->dirty_from == w->dirty_to) {
        w->dirty_to = 1u;
    }
    w->dirty_from = 0u;
    return table_flush(w);
}
