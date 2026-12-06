/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * HFS+'s bytes, decoded (`hfsplus_decode.h` says what and why). Each
 * structure is named as TN1150 names it, with its offsets as TN1150 gives
 * them; nothing here reads a disk.
 */

#include <string.h>

#include "hfsplus_decode.h"
#include "hfsplus_tables.h"

#include "../include/bytes.h"

static uint64_t get_be64(const uint8_t *p)
{
    return ((uint64_t)get_be32(p) << 32) | get_be32(p + 4);
}

/* HFS dates are seconds since 1904, local time on old Macs and UTC on HFS+
 * for everything but the volume's createDate. Before 1970 is given as 0. */
static uint32_t unix_time(uint32_t hfs)
{
    return hfs > HFSPLUS_EPOCH_DELTA ? hfs - HFSPLUS_EPOCH_DELTA : 0u;
}

/* HFSPlusForkData: logicalSize 0, clumpSize 8, totalBlocks 12, extents 16. */
static void fork_from(const uint8_t *p, struct hfsplus_fork *out)
{
    out->size = get_be64(p);
    out->blocks = get_be32(p + 12);
    hfsplus_extents_from(p + 16, out->extent);
}

void hfsplus_extents_from(const uint8_t *data, struct hfsplus_extent *out)
{
    unsigned i;

    for (i = 0; i < HFSPLUS_EXTENTS; i++) {
        out[i].start = get_be32(data + 8u * i);
        out[i].count = get_be32(data + 8u * i + 4u);
    }
}

/*
 * **HFSPlusVolumeHeader** (TN1150, "Volume Header"): signature 0, version
 * 2, attributes 4, modifyDate 20, fileCount 32, folderCount 36, blockSize
 * 40, totalBlocks 44, freeBlocks 48, extentsFile 192, catalogFile 272.
 */
bool hfsplus_volume_from(const uint8_t *h, struct hfsplus_volume *out,
                         const char **why)
{
    uint16_t sig = get_be16(h), version = get_be16(h + 2);
    uint32_t attributes = get_be32(h + 4);
    uint32_t bs = get_be32(h + 40);

    memset(out, 0, sizeof(*out));

    if (sig != 0x482Bu && sig != 0x4858u) {             /* "H+", "HX" */
        *why = "no HFS+ signature";
        return false;
    }

    /* kHFSPlusVersion 4, kHFSXVersion 5. */
    if ((sig == 0x482Bu && version != 4u) || (sig == 0x4858u && version != 5u)) {
        *why = "an HFS+ version this does not know";
        return false;
    }

    /* "a power of two ... at least 512" (blockSize). */
    if (bs < 512u || (bs & (bs - 1u)) != 0u) {
        *why = "a block size that is not a power of two";
        return false;
    }

    out->hfsx = sig == 0x4858u;
    out->journaled = (attributes & 0x2000u) != 0u;     /* kHFSVolumeJournaledBit */
    out->clean = (attributes & 0x0100u) != 0u;         /* kHFSVolumeUnmountedBit */
    out->block_size = bs;
    out->total_blocks = get_be32(h + 44);
    out->free_blocks = get_be32(h + 48);
    out->files = get_be32(h + 32);
    out->folders = get_be32(h + 36);
    out->modified = unix_time(get_be32(h + 20));
    fork_from(h + 192, &out->extents);
    fork_from(h + 272, &out->catalog);

    if (out->free_blocks > out->total_blocks || out->total_blocks == 0u) {
        *why = "more free blocks than blocks";
        return false;
    }

    if (out->catalog.extent[0].count == 0u || out->catalog.size == 0u) {
        *why = "no catalog";
        return false;
    }

    return true;
}

/*
 * **HFS Master Directory Block** (Inside Macintosh: Files, and TN1150's
 * "HFS Wrapper"): drSigWord "BD" at 0, drAlBlkSiz 20, drAlBlSt 28 (in
 * 512-byte sectors), drEmbedSigWord 124 and drEmbedExtent 126 (start,
 * count, 16 bits each, in allocation blocks).
 */
bool hfsplus_wrapped_at(const uint8_t *mdb, uint64_t *offset)
{
    uint32_t block = get_be32(mdb + 20);

    if (get_be16(mdb) != 0x4244u || get_be16(mdb + 124) != 0x482Bu
        || block == 0u || (block % 512u) != 0u) {
        return false;
    }

    *offset = (uint64_t)get_be16(mdb + 28) * 512u
              + (uint64_t)get_be16(mdb + 126) * block;
    return true;
}

/*
 * **A node's descriptor** (BTNodeDescriptor): fLink 0, bLink 4, kind 8,
 * height 9, numRecords 10. The record offsets sit at the node's end, one
 * 16-bit offset a record from the last two bytes backwards, and one more
 * for the free space.
 */
bool hfsplus_node_from(const uint8_t *node, unsigned size, struct hfsplus_node *out)
{
    out->next = get_be32(node);
    out->kind = (int8_t)node[8];
    out->height = node[9];
    out->records = get_be16(node + 10);

    if (out->kind < HFSPLUS_NODE_LEAF || out->kind > HFSPLUS_NODE_MAP) {
        return false;
    }

    /* 14 bytes of descriptor, and two bytes of offset a record and one. */
    return 14u + 2u * ((unsigned)out->records + 1u) <= size;
}

bool hfsplus_record(const uint8_t *node, unsigned size, unsigned i,
                    const uint8_t **at, unsigned *length)
{
    uint16_t records = get_be16(node + 10);
    unsigned start, end;

    if (i >= records || 14u + 2u * ((unsigned)records + 1u) > size) {
        return false;
    }

    start = get_be16(node + size - 2u * (i + 1u));
    end = get_be16(node + size - 2u * (i + 2u));        /* the next's start */

    /* Records lie between the descriptor and the offsets, in order. */
    if (start < 14u || end < start || end > size - 2u * ((unsigned)records + 1u)) {
        return false;
    }

    *at = node + start;
    *length = end - start;
    return true;
}

/*
 * **BTHeaderRec**, the header node's first record: treeDepth 0, rootNode 2,
 * leafRecords 6, firstLeafNode 10, lastLeafNode 14, nodeSize 18,
 * maxKeyLength 20, totalNodes 22, freeNodes 26, keyCompareType 37,
 * attributes 38 (kBTBigKeysMask 2, kBTVariableIndexKeysMask 4).
 */
bool hfsplus_btree_from(const uint8_t *node0, unsigned size, struct hfsplus_btree *out,
                        const char **why)
{
    /* The header record is always the first, straight after the 14-byte
     * descriptor - which is what lets it be read before the node's size,
     * and so where its record offsets are, is known. */
    const uint8_t *rec = node0 + 14;
    uint16_t ns;
    uint32_t attributes;

    memset(out, 0, sizeof(*out));

    if (size < 512u || (int8_t)node0[8] != HFSPLUS_NODE_HEADER
        || get_be16(node0 + 10) < 3u) {
        *why = "no B-tree header node";
        return false;
    }

    ns = get_be16(rec + 18);

    /* "nodeSize ... a power of two, from 512 through 32,768". */
    if (ns < 512u || ns > 32768u || (ns & (ns - 1u)) != 0u) {
        *why = "a B-tree node size that is not a power of two";
        return false;
    }

    attributes = get_be32(rec + 38);
    out->depth = get_be16(rec);
    out->root = get_be32(rec + 2);
    out->first_leaf = get_be32(rec + 10);
    out->node_size = ns;
    out->max_key = get_be16(rec + 20);
    out->total_nodes = get_be32(rec + 22);
    out->binary_names = rec[37] == 0xBCu;
    out->variable_index_keys = (attributes & 4u) != 0u;

    if ((attributes & 2u) == 0u) {
        *why = "a B-tree without 16-bit key lengths";     /* HFS's, not HFS+'s */
        return false;
    }

    if (out->root >= out->total_nodes && out->depth != 0u) {
        *why = "a root node past the tree's end";
        return false;
    }

    return true;
}

/* Where a key's record data begins: after the key in a leaf, and in an
 * index node after the key or after the longest key when index keys are
 * of a fixed length (the extents file's are). */
static unsigned data_after(unsigned key_length, bool index_node,
                           const struct hfsplus_btree *t)
{
    if (index_node && !t->variable_index_keys) {
        key_length = t->max_key;
    }

    return 2u + key_length;
}

/*
 * **HFSPlusCatalogKey**: keyLength 0, parentID 2, nodeName 6 (length, then
 * that many UTF-16 units). keyLength counts what follows it.
 */
bool hfsplus_catkey_from(const uint8_t *rec, unsigned length, bool index_node,
                         const struct hfsplus_btree *t, struct hfsplus_catkey *out)
{
    unsigned key_length, units;

    if (length < 8u) {
        return false;
    }

    key_length = get_be16(rec);
    units = get_be16(rec + 6);

    if (key_length < 6u || units > HFSPLUS_NAME_UNITS || 6u + 2u * units > key_length
        || 2u + key_length > length) {
        return false;
    }

    out->parent = get_be32(rec + 2);
    out->name = rec + 8;
    out->units = units;
    out->data = data_after(key_length, index_node, t);

    return out->data <= length;
}

bool hfsplus_index_child(const uint8_t *rec, unsigned length, unsigned data,
                         uint32_t *child)
{
    if (data + 4u > length) {
        return false;
    }

    *child = get_be32(rec + data);
    return true;
}

/*
 * **HFSPlusCatalogFolder** and **HFSPlusCatalogFile** (88 and 248 bytes):
 * recordType 0, flags 2, valence (a folder) 4, folderID or fileID 8,
 * createDate 12, contentModDate 16, permissions 32 (ownerFlags 41,
 * fileMode 42, special 44), userInfo 48 (a file's fdType 48 and
 * fdCreator 52), a file's dataFork 88. **Thread records**: recordType 0,
 * parentID 4, nodeName 8.
 */
bool hfsplus_entry_from(const uint8_t *d, unsigned length, struct hfsplus_entry *out)
{
    memset(out, 0, sizeof(*out));

    if (length < 2u) {
        return false;
    }

    out->type = (int16_t)get_be16(d);

    switch (out->type) {
    case HFSPLUS_FOLDER:
    case HFSPLUS_FILE:
        if (length < (out->type == HFSPLUS_FOLDER ? 88u : 248u)) {
            return false;
        }

        out->id = get_be32(d + 8);
        out->created = unix_time(get_be32(d + 12));
        out->modified = unix_time(get_be32(d + 16));
        out->mode = get_be16(d + 42);
        out->compressed = (d[41] & 0x20u) != 0u;        /* UF_COMPRESSED */

        if (out->type == HFSPLUS_FOLDER) {
            out->valence = get_be32(d + 4);
            return true;
        }

        fork_from(d + 88, &out->data);

        /* A hard link is a file whose type and creator say so, its iNode's
         * number in `special` (TN1150, "Hard Links"). */
        if (memcmp(d + 48, "hlnk", 4) == 0 && memcmp(d + 52, "hfs+", 4) == 0) {
            out->hard_link = true;
            out->link = get_be32(d + 44);
        } else if (memcmp(d + 48, "fdrp", 4) == 0 && memcmp(d + 52, "MACS", 4) == 0) {
            out->folder_link = true;
            out->link = get_be32(d + 44);
        }

        return true;

    case HFSPLUS_FOLDER_THREAD:
    case HFSPLUS_FILE_THREAD:
        if (length < 10u) {
            return false;
        }

        out->thread_parent = get_be32(d + 4);
        return true;

    default:
        return false;
    }
}

bool hfsplus_thread_name(const uint8_t *d, unsigned length,
                         const uint8_t **name, unsigned *units)
{
    if (length < 10u) {
        return false;
    }

    *units = get_be16(d + 8);

    if (*units > HFSPLUS_NAME_UNITS || 10u + 2u * *units > length) {
        return false;
    }

    *name = d + 10;
    return true;
}

/*
 * **HFSPlusExtentKey** (12 bytes): keyLength 0 (10), forkType 2, pad 3,
 * fileID 4, startBlock 8. Its record is eight HFSPlusExtentDescriptors.
 */
bool hfsplus_extkey_from(const uint8_t *rec, unsigned length, bool index_node,
                         const struct hfsplus_btree *t, struct hfsplus_extkey *key,
                         unsigned *data)
{
    unsigned key_length;

    if (length < 12u) {
        return false;
    }

    key_length = get_be16(rec);

    if (key_length < 10u) {
        return false;
    }

    key->fork = rec[2];
    key->file = get_be32(rec + 4);
    key->start = get_be32(rec + 8);
    *data = data_after(key_length, index_node, t);

    return *data + (index_node ? 4u : 8u * HFSPLUS_EXTENTS) <= length;
}

/* "fileID, then forkType, then startBlock" (TN1150, "Extents Overflow File"). */
int hfsplus_extkey_order(const struct hfsplus_extkey *a, const struct hfsplus_extkey *b)
{
    if (a->file != b->file) {
        return a->file < b->file ? -1 : 1;
    }

    if (a->fork != b->fork) {
        return a->fork < b->fork ? -1 : 1;
    }

    if (a->start != b->start) {
        return a->start < b->start ? -1 : 1;
    }

    return 0;
}

/* --- Names ---------------------------------------------------------------- */

/* A base and a mark that compose, or 0: a binary search of the pairs. */
static uint32_t composed(uint32_t base, uint32_t mark)
{
    unsigned lo = 0, hi = HFSPLUS_COMPOSE_COUNT;

    while (lo < hi) {
        unsigned mid = (lo + hi) / 2u;
        uint32_t b = hfsplus_compose[mid][0], m = hfsplus_compose[mid][1];

        if (b == base && m == mark) {
            return hfsplus_compose[mid][2];
        }

        if (b < base || (b == base && m < mark)) {
            lo = mid + 1u;
        } else {
            hi = mid;
        }
    }

    return 0;
}

static uint32_t folded(uint32_t c)
{
    unsigned lo = 0, hi = HFSPLUS_FOLD_COUNT;

    if (c < 0x80u) {
        return (c >= 'A' && c <= 'Z') ? c + 32u : c;
    }

    while (lo < hi) {
        unsigned mid = (lo + hi) / 2u;

        if (hfsplus_fold[mid][0] == c) {
            return hfsplus_fold[mid][1];
        }

        if (hfsplus_fold[mid][0] < c) {
            lo = mid + 1u;
        } else {
            hi = mid;
        }
    }

    return c;
}

static unsigned put_utf8(char *out, unsigned at, unsigned size, uint32_t c)
{
    unsigned need = c < 0x80u ? 1u : c < 0x800u ? 2u : c < 0x10000u ? 3u : 4u;

    if (at + need + 1u > size) {
        return at;                      /* cut at a character's edge */
    }

    if (need == 1u) {
        out[at] = (char)c;
    } else if (need == 2u) {
        out[at] = (char)(0xC0u | (c >> 6));
        out[at + 1u] = (char)(0x80u | (c & 0x3Fu));
    } else if (need == 3u) {
        out[at] = (char)(0xE0u | (c >> 12));
        out[at + 1u] = (char)(0x80u | ((c >> 6) & 0x3Fu));
        out[at + 2u] = (char)(0x80u | (c & 0x3Fu));
    } else {
        out[at] = (char)(0xF0u | (c >> 18));
        out[at + 1u] = (char)(0x80u | ((c >> 12) & 0x3Fu));
        out[at + 2u] = (char)(0x80u | ((c >> 6) & 0x3Fu));
        out[at + 3u] = (char)(0x80u | (c & 0x3Fu));
    }

    return at + need;
}

unsigned hfsplus_name_utf8(const uint8_t *be, unsigned units, char *out, unsigned size)
{
    unsigned i = 0, at = 0;
    uint32_t held = 0;                  /* a character waiting for its marks */
    bool holding = false;

    if (size == 0u) {
        return 0;
    }

    while (i < units) {
        uint32_t c = get_be16(be + 2u * i++);

        /* A surrogate pair is one character; a lone half is U+FFFD. */
        if (c >= 0xD800u && c < 0xDC00u && i < units) {
            uint32_t low = get_be16(be + 2u * i);

            if (low >= 0xDC00u && low < 0xE000u) {
                c = 0x10000u + ((c - 0xD800u) << 10) + (low - 0xDC00u);
                i++;
            } else {
                c = 0xFFFDu;
            }
        } else if (c >= 0xD800u && c < 0xE000u) {
            c = 0xFFFDu;
        }

        if (c == '/') {
            c = ':';
        }

        if (holding) {
            uint32_t both = composed(held, c);

            if (both != 0u) {
                held = both;            /* e, then the acute: é, still held */
                continue;
            }

            at = put_utf8(out, at, size, held);
        }

        held = c;
        holding = true;
    }

    if (holding) {
        at = put_utf8(out, at, size, held);
    }

    out[at] = '\0';
    return at;
}

/* The next character of a UTF-8 string, or 0 at its end; a broken byte
 * stands for itself, so it can only ever match itself. */
static uint32_t next_utf8(const char **s)
{
    const uint8_t *p = (const uint8_t *)*s;
    uint32_t c = p[0];
    unsigned more = 0, k;

    if (c == 0u) {
        return 0;
    }

    if (c >= 0xF0u && c < 0xF8u) {
        more = 3;
        c &= 0x07u;
    } else if (c >= 0xE0u) {
        more = 2;
        c &= 0x0Fu;
    } else if (c >= 0xC0u) {
        more = 1;
        c &= 0x1Fu;
    }

    for (k = 1; k <= more; k++) {
        if ((p[k] & 0xC0u) != 0x80u) {
            *s += 1;
            return 0xDC00u | p[0];      /* not a character: itself */
        }

        c = (c << 6) | (p[k] & 0x3Fu);
    }

    *s += 1u + more;
    return c;
}

bool hfsplus_name_same(const char *stored, const char *asked, bool fold)
{
    for (;;) {
        uint32_t a = next_utf8(&stored), b = next_utf8(&asked);

        if (fold) {
            a = folded(a);
            b = folded(b);
        }

        if (a != b) {
            return false;
        }

        if (a == 0u) {
            return true;
        }
    }
}

/* --- The walk ------------------------------------------------------------ */

/*
 * **Which block of the volume holds a file's block `block`**: the fork's
 * own eight extents first, then the extents overflow file, whose records
 * are keyed by the file, the fork and the first block each covers. `*run`
 * says how many blocks follow it on the volume in the same piece.
 */
static enum hfsplus_result block_of(struct hfsplus_mount *m, const struct hfsplus_fork *f,
                                    uint32_t file, uint8_t fork, uint32_t block,
                                    uint32_t *at, uint32_t *run);

static enum hfsplus_result fork_bytes(struct hfsplus_mount *m, const struct hfsplus_fork *f,
                                      uint32_t file, uint8_t fork, uint64_t offset,
                                      uint64_t bytes, uint8_t *to)
{
    const uint32_t bs = m->vol.block_size;

    while (bytes > 0u) {
        uint32_t block = (uint32_t)(offset / bs), at = 0, run = 0;
        uint64_t inside = offset % bs, span, chunk;
        enum hfsplus_result r = block_of(m, f, file, fork, block, &at, &run);

        if (r != HFSPLUS_OK) {
            return r;
        }

        if ((uint64_t)at + run > m->vol.total_blocks) {
            return HFSPLUS_DAMAGED;     /* a piece past the volume's end */
        }

        span = (uint64_t)run * bs - inside;
        chunk = bytes < span ? bytes : span;

        /* The reader is told byte counts that fit an unsigned. */
        if (chunk > 0x40000000u) {
            chunk = 0x40000000u;
        }

        if (!m->read(m->ctx, m->base + (uint64_t)at * bs + inside, (unsigned)chunk, to)) {
            return HFSPLUS_UNREAD;
        }

        to += chunk;
        offset += chunk;
        bytes -= chunk;
    }

    return HFSPLUS_OK;
}

/* Node `n` of the catalog (`cat`) or the extents file, into its buffer. */
static enum hfsplus_result node_read(struct hfsplus_mount *m, bool cat, uint32_t n,
                                     struct hfsplus_node *out)
{
    const struct hfsplus_btree *t = cat ? &m->cat : &m->ext;
    uint8_t *buf = cat ? m->cat_node : m->ext_node;
    enum hfsplus_result r;

    if (n >= t->total_nodes && t->total_nodes != 0u) {
        return HFSPLUS_DAMAGED;
    }

    r = fork_bytes(m, cat ? &m->vol.catalog : &m->vol.extents,
                   cat ? HFSPLUS_CATALOG_FILE : HFSPLUS_EXTENTS_FILE, 0,
                   (uint64_t)n * t->node_size, t->node_size, buf);

    if (r != HFSPLUS_OK) {
        return r;
    }

    return hfsplus_node_from(buf, t->node_size, out) ? HFSPLUS_OK : HFSPLUS_DAMAGED;
}

/* A tree is never deeper than this: TN1150's kHFSMaxDepth is 8. */
#define TREE_DEEPEST 16u

static enum hfsplus_result block_of(struct hfsplus_mount *m, const struct hfsplus_fork *f,
                                    uint32_t file, uint8_t fork, uint32_t block,
                                    uint32_t *at, uint32_t *run)
{
    const struct hfsplus_extkey want = { fork, file, block };
    struct hfsplus_extent pieces[HFSPLUS_EXTENTS];
    struct hfsplus_node nd;
    uint32_t first = 0, n;
    unsigned depth, i;
    enum hfsplus_result r;

    for (i = 0; i < HFSPLUS_EXTENTS && f->extent[i].count != 0u; i++) {
        if (block < first + f->extent[i].count) {
            *at = f->extent[i].start + (block - first);
            *run = f->extent[i].count - (block - first);
            return HFSPLUS_OK;
        }

        first += f->extent[i].count;
    }

    /* The extents file has no overflow of its own; nor has a fork whose
     * eight pieces are not all used. */
    if (file == HFSPLUS_EXTENTS_FILE || i < HFSPLUS_EXTENTS || m->ext.depth == 0u) {
        return HFSPLUS_DAMAGED;
    }

    n = m->ext.root;

    for (depth = 0; depth < TREE_DEEPEST; depth++) {
        const uint8_t *rec = NULL;
        unsigned length = 0, data = 0, chosen = 0;
        bool any = false;
        struct hfsplus_extkey k;

        r = node_read(m, false, n, &nd);

        if (r != HFSPLUS_OK) {
            return r;
        }

        /* The last record whose key is at or before the one wanted. */
        for (i = 0; i < nd.records; i++) {
            if (!hfsplus_record(m->ext_node, m->ext.node_size, i, &rec, &length)
                || !hfsplus_extkey_from(rec, length, nd.kind == HFSPLUS_NODE_INDEX,
                                        &m->ext, &k, &data)) {
                return HFSPLUS_DAMAGED;
            }

            if (hfsplus_extkey_order(&k, &want) > 0) {
                break;
            }

            chosen = i;
            any = true;
        }

        if (!any) {
            return HFSPLUS_DAMAGED;
        }

        (void)hfsplus_record(m->ext_node, m->ext.node_size, chosen, &rec, &length);
        (void)hfsplus_extkey_from(rec, length, nd.kind == HFSPLUS_NODE_INDEX,
                                  &m->ext, &k, &data);

        if (nd.kind == HFSPLUS_NODE_INDEX) {
            if (!hfsplus_index_child(rec, length, data, &n)) {
                return HFSPLUS_DAMAGED;
            }

            continue;
        }

        if (nd.kind != HFSPLUS_NODE_LEAF || k.file != file || k.fork != fork) {
            return HFSPLUS_DAMAGED;     /* the file has fewer pieces than its size */
        }

        hfsplus_extents_from(rec + data, pieces);
        first = k.start;

        for (i = 0; i < HFSPLUS_EXTENTS && pieces[i].count != 0u; i++) {
            if (block < first + pieces[i].count) {
                *at = pieces[i].start + (block - first);
                *run = pieces[i].count - (block - first);
                return HFSPLUS_OK;
            }

            first += pieces[i].count;
        }

        return HFSPLUS_DAMAGED;
    }

    return HFSPLUS_DAMAGED;
}

bool hfsplus_mount(struct hfsplus_mount *m, hfsplus_read_fn read, void *ctx,
                   uint8_t *cat_node, uint8_t *ext_node, const char **why)
{
    uint64_t inner = 0;
    struct hfsplus_node nd;

    memset(m, 0, sizeof(*m));
    *why = NULL;
    m->read = read;
    m->ctx = ctx;
    m->cat_node = cat_node;
    m->ext_node = ext_node;

    if (!read(ctx, 1024u, 512u, cat_node)) {
        *why = "the volume header could not be read";
        return false;
    }

    if (hfsplus_wrapped_at(cat_node, &inner)) {
        m->base = inner;

        if (!read(ctx, inner + 1024u, 512u, cat_node)) {
            *why = "the wrapped volume's header could not be read";
            return false;
        }
    }

    if (!hfsplus_volume_from(cat_node, &m->vol, why)) {
        return false;
    }

    /* Each tree's header node, read with a node size of 512 first - the
     * least there is - to learn its real one. */
    m->ext.node_size = 512u;
    m->cat.node_size = 512u;

    if (fork_bytes(m, &m->vol.extents, HFSPLUS_EXTENTS_FILE, 0, 0, 512u, ext_node)
            != HFSPLUS_OK
        || !hfsplus_btree_from(ext_node, 512u, &m->ext, why)) {
        if (*why == NULL) {
            *why = "the extents file could not be read";
        }

        return false;
    }

    if (fork_bytes(m, &m->vol.catalog, HFSPLUS_CATALOG_FILE, 0, 0, 512u, cat_node)
            != HFSPLUS_OK
        || !hfsplus_btree_from(cat_node, 512u, &m->cat, why)) {
        if (*why == NULL) {
            *why = "the catalog could not be read";
        }

        return false;
    }

    if (m->cat.node_size > HFSPLUS_NODE_MOST || m->ext.node_size > HFSPLUS_NODE_MOST) {
        *why = "a B-tree node larger than 32 KB";
        return false;
    }

    /* The header node again, whole, to hold the tree to its own size. */
    if (node_read(m, true, 0, &nd) != HFSPLUS_OK || nd.kind != HFSPLUS_NODE_HEADER) {
        *why = "the catalog's header node does not hold";
        return false;
    }

    m->fold = !m->cat.binary_names;
    return true;
}

/*
 * **A folder's records, in order** - the walk every lookup and listing is.
 * The catalog is sorted by parent and then by name, and a folder's thread
 * record, keyed by its own number and an empty name, comes before all of
 * its children. So the index is descended by the parent alone: at each
 * level the last record whose key is at or before (folder, "") - its
 * parent smaller, or equal with an empty name - which needs no name
 * ordering at all. Then the leaves are followed until the parent changes.
 * `visit` is handed each record of the folder and returns false to stop.
 */
typedef bool (*visit_fn)(struct hfsplus_mount *m, void *ctx,
                         const struct hfsplus_catkey *k, const uint8_t *data,
                         unsigned length);

static enum hfsplus_result folder_walk(struct hfsplus_mount *m, uint32_t folder,
                                       visit_fn visit, void *ctx)
{
    struct hfsplus_node nd;
    uint32_t n = m->cat.root, leaves = 0;
    unsigned depth, i;
    enum hfsplus_result r;

    if (m->cat.depth == 0u) {
        return HFSPLUS_NOT_FOUND;       /* an empty catalog */
    }

    for (depth = 0;; depth++) {
        const uint8_t *rec = NULL;
        unsigned length = 0, chosen = 0;
        struct hfsplus_catkey k;

        if (depth >= TREE_DEEPEST) {
            return HFSPLUS_DAMAGED;
        }

        r = node_read(m, true, n, &nd);

        if (r != HFSPLUS_OK) {
            return r;
        }

        if (nd.kind == HFSPLUS_NODE_LEAF) {
            break;
        }

        if (nd.kind != HFSPLUS_NODE_INDEX || nd.records == 0u) {
            return HFSPLUS_DAMAGED;
        }

        for (i = 0; i < nd.records; i++) {
            if (!hfsplus_record(m->cat_node, m->cat.node_size, i, &rec, &length)
                || !hfsplus_catkey_from(rec, length, true, &m->cat, &k)) {
                return HFSPLUS_DAMAGED;
            }

            if (k.parent > folder || (k.parent == folder && k.units > 0u)) {
                break;
            }

            chosen = i;
        }

        (void)hfsplus_record(m->cat_node, m->cat.node_size, chosen, &rec, &length);
        (void)hfsplus_catkey_from(rec, length, true, &m->cat, &k);

        if (!hfsplus_index_child(rec, length, k.data, &n)) {
            return HFSPLUS_DAMAGED;
        }
    }

    /* The leaves, from the one reached, until the folder's records end. */
    for (;;) {
        for (i = 0; i < nd.records; i++) {
            const uint8_t *rec = NULL;
            unsigned length = 0;
            struct hfsplus_catkey k;

            if (!hfsplus_record(m->cat_node, m->cat.node_size, i, &rec, &length)
                || !hfsplus_catkey_from(rec, length, false, &m->cat, &k)) {
                return HFSPLUS_DAMAGED;
            }

            if (k.parent < folder) {
                continue;
            }

            if (k.parent > folder) {
                return HFSPLUS_OK;
            }

            if (!visit(m, ctx, &k, rec + k.data, length - k.data)) {
                return HFSPLUS_OK;
            }
        }

        if (nd.next == 0u) {
            return HFSPLUS_OK;
        }

        /* A chain of leaves longer than the tree has nodes goes round. */
        if (++leaves > m->cat.total_nodes) {
            return HFSPLUS_DAMAGED;
        }

        r = node_read(m, true, nd.next, &nd);

        if (r != HFSPLUS_OK) {
            return r;
        }

        if (nd.kind != HFSPLUS_NODE_LEAF) {
            return HFSPLUS_DAMAGED;
        }
    }
}

/* HFS+'s own at the root: the hard links' two folders, whose names begin
 * with four noughts and a dot, and the journal's two files. */
static bool private_name(const struct hfsplus_catkey *k, const char *utf8)
{
    if (k->units > 0u && k->name[0] == 0u && k->name[1] == 0u) {
        return true;                    /* "\0\0\0\0HFS+ Private Data" */
    }

    return strcmp(utf8, ".HFS+ Private Directory Data\r") == 0
           || strcmp(utf8, ".journal") == 0
           || strcmp(utf8, ".journal_info_block") == 0;
}

struct name_ctx {
    char *out;
    unsigned size;
    bool found;
};

static bool name_visit(struct hfsplus_mount *m, void *ctx, const struct hfsplus_catkey *k,
                       const uint8_t *data, unsigned length)
{
    struct name_ctx *c = ctx;
    const uint8_t *name;
    unsigned units;

    (void)m;

    /* The thread is keyed by the folder's own number and an empty name. */
    if (k->units == 0u && length >= 2u && data[1] == HFSPLUS_FOLDER_THREAD
        && hfsplus_thread_name(data, length, &name, &units)) {
        (void)hfsplus_name_utf8(name, units, c->out, c->size);
        c->found = true;
    }

    return false;                       /* the thread comes first, or not at all */
}

bool hfsplus_volume_name(struct hfsplus_mount *m, char *out, unsigned size)
{
    struct name_ctx c = { out, size, false };

    if (size > 0u) {
        out[0] = '\0';
    }

    return folder_walk(m, HFSPLUS_ROOT_FOLDER, name_visit, &c) == HFSPLUS_OK && c.found;
}

struct lookup_ctx {
    const char *name;
    struct hfsplus_found *out;
    bool found, bad;
};

static bool lookup_visit(struct hfsplus_mount *m, void *ctx, const struct hfsplus_catkey *k,
                         const uint8_t *data, unsigned length)
{
    struct lookup_ctx *c = ctx;

    if (k->units == 0u) {
        return true;                    /* the folder's own thread */
    }

    (void)hfsplus_name_utf8(k->name, k->units, c->out->name, sizeof(c->out->name));

    if (!hfsplus_name_same(c->out->name, c->name, m->fold)) {
        return true;
    }

    if (!hfsplus_entry_from(data, length, &c->out->e)
        || (c->out->e.type != HFSPLUS_FOLDER && c->out->e.type != HFSPLUS_FILE)) {
        c->bad = true;
        return false;
    }

    c->found = true;
    return false;
}

enum hfsplus_result hfsplus_lookup(struct hfsplus_mount *m, uint32_t parent,
                                   const char *name, struct hfsplus_found *out)
{
    struct lookup_ctx c = { name, out, false, false };
    enum hfsplus_result r = folder_walk(m, parent, lookup_visit, &c);

    if (r != HFSPLUS_OK) {
        return r;
    }

    if (c.bad) {
        return HFSPLUS_DAMAGED;
    }

    return c.found ? HFSPLUS_OK : HFSPLUS_NOT_FOUND;
}

enum hfsplus_result hfsplus_resolve(struct hfsplus_mount *m, const char *path,
                                    struct hfsplus_found *out)
{
    uint32_t parent = HFSPLUS_ROOT_FOLDER;
    char name[HFSPLUS_NAME_BYTES];

    memset(out, 0, sizeof(*out));
    out->e.type = HFSPLUS_FOLDER;
    out->e.id = HFSPLUS_ROOT_FOLDER;

    while (*path != '\0') {
        unsigned n = 0;
        enum hfsplus_result r;

        while (*path == '/') {
            path++;
        }

        if (*path == '\0') {
            break;
        }

        if (out->e.type != HFSPLUS_FOLDER) {
            return HFSPLUS_NOT_FOLDER;
        }

        while (*path != '\0' && *path != '/') {
            if (n + 1u >= sizeof(name)) {
                return HFSPLUS_NOT_FOUND;
            }

            name[n++] = *path++;
        }

        name[n] = '\0';
        parent = out->e.id;
        r = hfsplus_lookup(m, parent, name, out);

        if (r != HFSPLUS_OK) {
            return r;
        }
    }

    return HFSPLUS_OK;
}

struct list_ctx {
    unsigned skip;
    hfsplus_each_fn each;
    void *ctx;
    bool *more;
    bool bad;
    uint32_t folder;
};

static bool list_visit(struct hfsplus_mount *m, void *ctx, const struct hfsplus_catkey *k,
                       const uint8_t *data, unsigned length)
{
    struct list_ctx *c = ctx;
    struct hfsplus_found f;

    (void)m;

    if (k->units == 0u) {
        return true;
    }

    (void)hfsplus_name_utf8(k->name, k->units, f.name, sizeof(f.name));

    if (c->folder == HFSPLUS_ROOT_FOLDER && private_name(k, f.name)) {
        return true;
    }

    if (!hfsplus_entry_from(data, length, &f.e)
        || (f.e.type != HFSPLUS_FOLDER && f.e.type != HFSPLUS_FILE)) {
        c->bad = true;
        return false;
    }

    if (c->skip > 0u) {
        c->skip--;
        return true;
    }

    if (!c->each(c->ctx, &f)) {
        *c->more = true;
        return false;
    }

    return true;
}

enum hfsplus_result hfsplus_list(struct hfsplus_mount *m, uint32_t folder, unsigned skip,
                                 hfsplus_each_fn each, void *ctx, bool *more)
{
    struct list_ctx c = { skip, each, ctx, more, false, folder };
    enum hfsplus_result r;

    *more = false;
    r = folder_walk(m, folder, list_visit, &c);

    if (r != HFSPLUS_OK && r != HFSPLUS_NOT_FOUND) {
        return r;
    }

    return c.bad ? HFSPLUS_DAMAGED : HFSPLUS_OK;
}

enum hfsplus_result hfsplus_read(struct hfsplus_mount *m, const struct hfsplus_entry *e,
                                 uint64_t at, uint64_t want, uint8_t *to, uint64_t *took)
{
    enum hfsplus_result r;

    *took = 0;

    if (e->type != HFSPLUS_FILE) {
        return HFSPLUS_NOT_FOLDER;
    }

    if (e->compressed || e->hard_link || e->folder_link) {
        return HFSPLUS_UNSUPPORTED;
    }

    if (at >= e->data.size) {
        return HFSPLUS_OK;
    }

    if (want > e->data.size - at) {
        want = e->data.size - at;
    }

    /* A size the pieces cannot hold is a file the volume describes wrongly. */
    if (e->data.size > (uint64_t)e->data.blocks * m->vol.block_size) {
        return HFSPLUS_DAMAGED;
    }

    r = fork_bytes(m, &e->data, e->id, 0, at, want, to);

    if (r == HFSPLUS_OK) {
        *took = want;
    }

    return r;
}
