/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_PICTURE_LUA_H
#define KOSMOS_PICTURE_LUA_H

/*
 * **A decoded picture, as another kit's Lua door is handed it**: the
 * userdata `picture.read` returns, so the Canvas Kit's door can lay its
 * rows into a plane (`c:place`) without its pixels ever crossing Lua.
 * The rows are the Picture Kit's to free, when the picture is freed or
 * collected.
 */

#include <stddef.h>
#include <stdint.h>

#define PICTURE_MT "kosmos.picture"

struct picture_held {
    void *rows;                     /* NULL once freed */
    unsigned w, h, depth;           /* depth 8: words 0xAARRGGBB; 16: RGBA */
    size_t pitch;                   /* bytes */
};

/*
 * A file whole, read through the Storage Kit into memory the caller frees
 * with `free`: NULL and why when there is no such file, it is empty, it is
 * larger than `max`, or it could not be read. The Picture Kit opens every
 * picture with it and the Canvas Kit every layer's tiles.
 */
uint8_t *picture_file_read(const char *path, uint64_t max, size_t *n, const char **why);

#endif /* KOSMOS_PICTURE_LUA_H */
