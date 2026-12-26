/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_LIB_SAY_H
#define KOSMOS_LIB_SAY_H

/*
 * A line to the console server, for a process that holds the console's
 * endpoint and not the console.
 *
 * A driver may not own the console, because `owns_console` also hands out
 * every key and pointer event on the machine; so it reports the way any
 * other process does, as a client sending a write. This was two functions in
 * `powerbutton.c` and moved here when the xHCI driver became the second
 * process to need them: two copies of a request builder are two places a
 * change to `conproto.h` has to reach.
 *
 * **It is in `user/init/` and not with the drivers**, although four of its
 * eight callers are drivers. The other four - `drives`, `notify`, `net` and
 * `diskfs` - are servers, so what this serves is not "a driver" but any
 * process that was given the console's endpoint rather than the console,
 * and `user/init/` is where the code every process's image carries lives.
 *
 * A line is built in a fixed buffer - a server has no formatted-print
 * library - and sent in one request, so it cannot arrive in pieces with
 * another process's output between them. Anything past the buffer is cut.
 */

#include <stddef.h>

#define SAY_LINE_MAX  160

struct say_line {
    char   text[SAY_LINE_MAX];
    size_t at;
};

void say_begin(struct say_line *line);
void say_text(struct say_line *line, const char *s);
void say_dec(struct say_line *line, unsigned long n);
void say_hex(struct say_line *line, unsigned long n, unsigned digits);

/* Ends the line with a newline, sends it, and leaves it empty. */
void say_send(long console, struct say_line *line);

/* One string exactly as it stands, newline and all. */
void say(long console, const char *s);

/*
 * Three strings as one line, sent in one request: `say` once for each would
 * let another process's line in between. Cut at CON_TEXT_MAX.
 */
void say_joined(long console, const char *a, const char *b, const char *c);

#endif /* KOSMOS_LIB_SAY_H */
