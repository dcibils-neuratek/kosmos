/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Files put into an NTFS image on this Mac, through `libntfs-3g` built for
 * the host (`runtime/upstream/ntfs-3g/`, `make` rules beside `mkntfs`), for
 * `tools/ntfsimage.py`. `ntfscp` puts one file at a path that exists;
 * the suite wants the shapes a stick from Windows has, and they are each a
 * line on standard input, its fields apart by tabs - a name may hold spaces:
 *
 *   mkdir PATH                 a directory
 *   put PATH SOURCE            a file, from SOURCE on this Mac
 *   append PATH SOURCE         SOURCE's bytes added to PATH's end - between
 *                              two files, a file in fragments
 *   at PATH OFFSET SOURCE      SOURCE's bytes written at OFFSET: past the
 *                              end, a hole the library leaves sparse
 *   dosname PATH SHORT         SHORT given to PATH as the 8.3 name Windows
 *                              keeps beside a long one: a second name in
 *                              the directory for the same file
 *
 * The volume is mounted once and unmounted cleanly, so what Kosmos reads is
 * a volume Windows would call clean.
 */

#include "config.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include "types.h"
#include "attrib.h"
#include "dir.h"
#include "inode.h"
#include "unistr.h"
#include "volume.h"

static ntfs_volume *vol;

static void die(const char *what, const char *why)
{
    fprintf(stderr, "ntfsput: %s: %s\n", what, why);
    if (vol) {
        ntfs_umount(vol, FALSE);
    }
    exit(1);
}

/* The directory PATH is in, and the last component's name. */
static ntfs_inode *parent_of(char *path, char **leaf)
{
    char *slash = strrchr(path, '/');
    ntfs_inode *dir;

    if (slash == NULL) {
        *leaf = path;
        dir = ntfs_inode_open(vol, FILE_root);
    } else {
        *slash = '\0';
        *leaf = slash + 1;
        dir = ntfs_pathname_to_inode(vol, NULL, path);
        *slash = '/';
    }

    if (dir == NULL) {
        die(path, "its directory is not there");
    }

    return dir;
}

static ntfs_inode *create(char *path, mode_t type)
{
    char *leaf;
    ntfs_inode *dir = parent_of(path, &leaf);
    ntfschar *uname = NULL;
    int len = ntfs_mbstoucs(leaf, &uname);
    ntfs_inode *ni;

    if (len <= 0) {
        die(path, "a name that will not convert");
    }

    ni = ntfs_create(dir, const_cpu_to_le32(0), uname, (u8)len, type);
    free(uname);

    if (ni == NULL) {
        die(path, strerror(errno));
    }

    ntfs_inode_close(dir);
    return ni;
}

static void write_from(ntfs_inode *ni, const char *path, s64 at, const char *source)
{
    static char buf[1u << 16];
    FILE *f = fopen(source, "rb");
    ntfs_attr *na = ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0);
    size_t n;

    if (f == NULL) {
        die(source, "will not open");
    }

    if (na == NULL) {
        die(path, "has no data attribute");
    }

    if (at < 0) {
        at = na->data_size;
    }

    while ((n = fread(buf, 1, sizeof(buf), f)) > 0) {
        if (ntfs_attr_pwrite(na, at, (s64)n, buf) != (s64)n) {
            die(path, strerror(errno));
        }
        at += (s64)n;
    }

    fclose(f);
    ntfs_attr_close(na);
}

int main(int argc, char **argv)
{
    char line[2048];

    if (argc != 2) {
        fprintf(stderr, "usage: ntfsput IMAGE < commands\n");
        return 2;
    }

    vol = ntfs_mount(argv[1], 0);

    if (vol == NULL) {
        die(argv[1], strerror(errno));
    }

    while (fgets(line, sizeof(line), stdin)) {
        char *op = strtok(line, "\t\n");
        char *path = strtok(NULL, "\t\n");

        if (op == NULL) {
            continue;
        }

        if (path == NULL) {
            die(op, "names no path");
        }

        if (strcmp(op, "mkdir") == 0) {
            ntfs_inode_close(create(path, S_IFDIR));
        } else if (strcmp(op, "put") == 0) {
            char *source = strtok(NULL, "\n");
            ntfs_inode *ni = create(path, S_IFREG);

            if (source == NULL) {
                die(path, "names no source");
            }
            write_from(ni, path, 0, source);
            ntfs_inode_close(ni);
        } else if (strcmp(op, "append") == 0 || strcmp(op, "at") == 0) {
            char *offset = strcmp(op, "at") == 0 ? strtok(NULL, "\t\n") : NULL;
            char *source = strtok(NULL, "\n");
            ntfs_inode *ni = ntfs_pathname_to_inode(vol, NULL, path);

            if (ni == NULL || source == NULL) {
                die(path, "is not there, or names no source");
            }
            write_from(ni, path, offset ? atoll(offset) : -1, source);
            ntfs_inode_close(ni);
        } else if (strcmp(op, "dosname") == 0) {
            char *shortname = strtok(NULL, "\t\n");
            char *leaf;
            ntfs_inode *dir = parent_of(path, &leaf);
            ntfs_inode *ni = ntfs_pathname_to_inode(vol, NULL, path);

            if (ni == NULL || shortname == NULL) {
                die(path, "is not there, or names no short name");
            }
            /* It closes both, whatever it answers. */
            if (ntfs_set_ntfs_dos_name(ni, dir, shortname, strlen(shortname), 0) != 0) {
                die(path, strerror(errno));
            }
        } else {
            die(op, "is not a command");
        }
    }

    if (ntfs_umount(vol, FALSE) != 0) {
        vol = NULL;
        die(argv[1], "would not unmount cleanly");
    }

    return 0;
}
