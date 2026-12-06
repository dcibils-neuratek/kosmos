/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SERVERS_HFSPLUS_DECODE_H
#define KOSMOS_SERVERS_HFSPLUS_DECODE_H

/*
 * What the bytes of an HFS+ volume mean, for the drive server
 * (`docs/hfsplus.md`, `roadmap.md` 6i): the volume header, the HFS wrapper
 * an older Mac put round it, a B-tree node and its records, the catalog's
 * folders, files and threads, the extents overflow file's records, and the
 * names - UTF-16 on the volume, UTF-8 at `/Drives`.
 *
 * **Every rule is Apple's**: Technical Note TN1150, "HFS Plus Volume
 * Format", with Linux's `fs/hfsplus` as the second reading; the structure
 * each piece comes from is named beside it in `hfsplus_decode.c`. Pure, for
 * `fat_decode.c`'s reason: no I/O, so `tools/test_hfsplusdecode.c` asks it
 * the awkward questions a byte at a time and holds it to volumes this Mac's
 * own `hdiutil` made. Read only.
 *
 * Everything on the volume is big-endian.
 */

#include <stdbool.h>
#include <stdint.h>

#define HFSPLUS_EXTENTS         8u      /* in a fork, and in an overflow record */
#define HFSPLUS_NAME_UNITS      255u    /* HFSUniStr255 */
#define HFSPLUS_NAME_BYTES      (HFSPLUS_NAME_UNITS * 3u + 1u)  /* as UTF-8 */

/* The catalog's own numbers (TN1150, "Catalog File"). */
#define HFSPLUS_ROOT_PARENT     1u      /* the root folder's parent */
#define HFSPLUS_ROOT_FOLDER     2u
#define HFSPLUS_EXTENTS_FILE    3u
#define HFSPLUS_CATALOG_FILE    4u

/* Seconds from 1 January 1904, HFS's epoch, to 1970's. */
#define HFSPLUS_EPOCH_DELTA     2082844800u

struct hfsplus_extent {
    uint32_t start;             /* in allocation blocks */
    uint32_t count;
};

/* HFSPlusForkData: a file's bytes, the first eight pieces of them. */
struct hfsplus_fork {
    uint64_t size;              /* logicalSize */
    uint32_t blocks;            /* totalBlocks, every piece's */
    struct hfsplus_extent extent[HFSPLUS_EXTENTS];
};

/* HFSPlusVolumeHeader, what a reader needs of it. */
struct hfsplus_volume {
    bool     hfsx;              /* "HX": names may be case-sensitive */
    bool     journaled;         /* kHFSVolumeJournaledBit */
    bool     clean;             /* kHFSVolumeUnmountedBit: ejected properly */
    uint32_t block_size;        /* bytes in an allocation block */
    uint32_t total_blocks;
    uint32_t free_blocks;
    uint32_t files, folders;
    uint32_t modified;          /* modifyDate, seconds since 1970 */
    struct hfsplus_fork extents;    /* the extents overflow file */
    struct hfsplus_fork catalog;
};

/*
 * The volume header: the 512 bytes at offset 1024 of the volume. False,
 * with `why`, for anything TN1150 says is not one.
 */
bool hfsplus_volume_from(const uint8_t *header, struct hfsplus_volume *out,
                         const char **why);

/*
 * **An HFS volume wrapping an HFS+ one** (TN1150, "HFS Wrapper"): `mdb` is
 * the 512 bytes at offset 1024, an HFS Master Directory Block. True, with
 * the byte offset of the HFS+ volume inside it, when it wraps one.
 */
bool hfsplus_wrapped_at(const uint8_t *mdb, uint64_t *offset);

/* BTNodeDescriptor's kinds. */
enum hfsplus_node_kind {
    HFSPLUS_NODE_LEAF = -1,
    HFSPLUS_NODE_INDEX = 0,
    HFSPLUS_NODE_HEADER = 1,
    HFSPLUS_NODE_MAP = 2,
};

/* BTHeaderRec, from node 0. */
struct hfsplus_btree {
    uint16_t depth;
    uint32_t root;
    uint32_t first_leaf;
    uint16_t node_size;
    uint16_t max_key;
    uint32_t total_nodes;
    bool     binary_names;      /* keyCompareType kHFSBinaryCompare (HFSX) */
    bool     variable_index_keys;
};

bool hfsplus_btree_from(const uint8_t *node0, unsigned size, struct hfsplus_btree *out,
                        const char **why);

/* A node's descriptor, held to its own size: kind, height, how many records,
 * the next leaf. */
struct hfsplus_node {
    int      kind;
    uint8_t  height;
    uint16_t records;
    uint32_t next;              /* fLink */
};

bool hfsplus_node_from(const uint8_t *node, unsigned size, struct hfsplus_node *out);

/* Record `i` of a node: where it starts and how long it is, from the offsets
 * at the node's end. False for a record the offsets do not hold. */
bool hfsplus_record(const uint8_t *node, unsigned size, unsigned i,
                    const uint8_t **at, unsigned *length);

/* A catalog key (HFSPlusCatalogKey) and where the record's data begins. */
struct hfsplus_catkey {
    uint32_t parent;
    const uint8_t *name;        /* UTF-16BE, `units` long */
    unsigned units;
    unsigned data;              /* offset of the data in the record */
};

bool hfsplus_catkey_from(const uint8_t *rec, unsigned length, bool index_node,
                         const struct hfsplus_btree *t, struct hfsplus_catkey *out);

/* The child an index record points at: the four bytes after its key. */
bool hfsplus_index_child(const uint8_t *rec, unsigned length, unsigned data,
                         uint32_t *child);

/* A catalog leaf record's types. */
enum hfsplus_record_type {
    HFSPLUS_FOLDER = 1,
    HFSPLUS_FILE = 2,
    HFSPLUS_FOLDER_THREAD = 3,
    HFSPLUS_FILE_THREAD = 4,
};

/* A folder or a file, as a catalog leaf record says. */
struct hfsplus_entry {
    int      type;              /* enum hfsplus_record_type */
    uint32_t id;                /* folderID or fileID */
    uint32_t valence;           /* a folder: how many things it holds */
    uint32_t created, modified; /* seconds since 1970 */
    uint16_t mode;              /* BSD fileMode */
    bool     compressed;        /* UF_COMPRESSED: decmpfs, not read (H5) */
    bool     hard_link;         /* 'hlnk'/'hfs+': its bytes are an iNode's (H4) */
    bool     folder_link;       /* 'fdrp'/'MACS' (H4) */
    uint32_t link;              /* the iNode's number, for either */
    struct hfsplus_fork data;   /* a file's data fork */
    uint32_t thread_parent;     /* a thread: its folder or file's parent */
};

/* The record's data, after its key. False for a type this does not know
 * or a record too short for its type. */
bool hfsplus_entry_from(const uint8_t *data, unsigned length, struct hfsplus_entry *out);

/* A thread record's name (the folder or file it names), after its parent. */
bool hfsplus_thread_name(const uint8_t *data, unsigned length,
                         const uint8_t **name, unsigned *units);

/* HFSPlusExtentKey and the eight extents after it. */
struct hfsplus_extkey {
    uint8_t  fork;              /* 0 data, 0xFF resource */
    uint32_t file;
    uint32_t start;             /* the first block of the file these follow */
};

bool hfsplus_extkey_from(const uint8_t *rec, unsigned length, bool index_node,
                         const struct hfsplus_btree *t, struct hfsplus_extkey *key,
                         unsigned *data);

void hfsplus_extents_from(const uint8_t *data, struct hfsplus_extent *out);

/* Order of two extent keys, as the extents file sorts them: -1, 0 or 1. */
int hfsplus_extkey_order(const struct hfsplus_extkey *a, const struct hfsplus_extkey *b);

/*
 * **A name out**: UTF-16BE to UTF-8, composed (é as one character, as a
 * person typed it), with '/' - legal in a Mac name, a separator at
 * `/Drives` - given as ':', which is how macOS's own POSIX layer shows it.
 * Returns the bytes written, without the nought it always ends with.
 */
unsigned hfsplus_name_utf8(const uint8_t *units_be, unsigned units, char *out,
                           unsigned size);

/* Whether a name read from the volume (already UTF-8, from the above) is the
 * one asked for: exactly, or on a volume that folds case, folded. */
bool hfsplus_name_same(const char *stored, const char *asked, bool fold);


/* --- The walk ------------------------------------------------------------ */

/*
 * **A volume, mounted over a reader the caller supplies**: `read` puts
 * `bytes` of the volume from byte `offset` (of the drive's partition, so
 * the wrapper's offset is added here) into `to`. Still no I/O of its own:
 * the drive server hands it sectors through its region, the host test the
 * bytes of an image file - so both run this code, and the host test is the
 * walk the server does.
 *
 * `cat_node` and `ext_node` are the caller's, HFSPLUS_NODE_MOST bytes
 * each: one for the catalog's walk and one for the extents file's, which
 * a catalog node in more than eight pieces needs in the middle of it.
 */
#define HFSPLUS_NODE_MOST       32768u

typedef bool (*hfsplus_read_fn)(void *ctx, uint64_t offset, unsigned bytes, uint8_t *to);

struct hfsplus_mount {
    hfsplus_read_fn read;
    void    *ctx;
    uint64_t base;              /* the HFS+ volume's byte offset in the partition */
    struct hfsplus_volume vol;
    struct hfsplus_btree cat, ext;
    uint8_t *cat_node, *ext_node;
    bool     fold;              /* names found whatever their case */
};

bool hfsplus_mount(struct hfsplus_mount *m, hfsplus_read_fn read, void *ctx,
                   uint8_t *cat_node, uint8_t *ext_node, const char **why);

/* What a walk found: the entry, and its name as the volume spells it. */
struct hfsplus_found {
    struct hfsplus_entry e;
    char     name[HFSPLUS_NAME_BYTES];
};

enum hfsplus_result {
    HFSPLUS_OK = 0,
    HFSPLUS_NOT_FOUND,
    HFSPLUS_NOT_FOLDER,
    HFSPLUS_DAMAGED,            /* the volume's own structures disagree */
    HFSPLUS_UNREAD,             /* the reader failed */
    HFSPLUS_UNSUPPORTED,        /* compressed, or a link: not read yet (H4, H5) */
};

/* The volume's own name - the root folder's, held in its thread record -
 * as UTF-8. False when the catalog has no thread for the root. */
bool hfsplus_volume_name(struct hfsplus_mount *m, char *out, unsigned size);

/* `name` in the folder `parent`. */
enum hfsplus_result hfsplus_lookup(struct hfsplus_mount *m, uint32_t parent,
                                   const char *name, struct hfsplus_found *out);

/* A path inside the volume, '/' between names, "" the root folder. */
enum hfsplus_result hfsplus_resolve(struct hfsplus_mount *m, const char *path,
                                    struct hfsplus_found *out);

/*
 * The folder `folder`'s entries in the catalog's order, from the `skip`th:
 * `each` is called for each until it returns false. Sets `*more` when it
 * stopped one early. HFS+'s own private folders - the hard links' and
 * the journal's files at the root - are left out.
 */
typedef bool (*hfsplus_each_fn)(void *ctx, const struct hfsplus_found *f);

enum hfsplus_result hfsplus_list(struct hfsplus_mount *m, uint32_t folder, unsigned skip,
                                 hfsplus_each_fn each, void *ctx, bool *more);

/* `want` bytes of a file's data fork from `at`, into `to`; `*took` says how
 * many came, short only at the file's end. */
enum hfsplus_result hfsplus_read(struct hfsplus_mount *m, const struct hfsplus_entry *e,
                                 uint64_t at, uint64_t want, uint8_t *to, uint64_t *took);

#endif /* KOSMOS_SERVERS_HFSPLUS_DECODE_H */
