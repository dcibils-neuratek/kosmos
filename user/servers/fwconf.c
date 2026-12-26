/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#include "fwconf.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "fwrules.h"

static const char *const REACH[] = { "nobody", "chosen", "local", "anyone" };

static const struct {
    const char *word;
    uint32_t flag;
} SWITCHES[] = {
    { "firewall", FW_ON }, { "ping", FW_PING }, { "guard", FW_GUARD }, { "disconnected", FW_CUT },
};

#define SWITCH_COUNT (sizeof(SWITCHES) / sizeof(SWITCHES[0]))

void fwconf_init(struct fwconf *c)
{
    memset(c, 0, sizeof(*c));
    c->flags = FW_ON | FW_PING | FW_GUARD;
}

void fwconf_free(struct fwconf *c)
{
    uint32_t i;

    for (i = 0; i < c->programs; i++) {
        free(c->program[i].chosen);
    }

    free(c->network);
    free(c->program);
    free(c->block);
    memset(c, 0, sizeof(*c));
}

/* Room for one more of `size` bytes after the `count` at `*list`. */
static void *one_more(void *list, uint32_t count, size_t size)
{
    void **at = list;
    void *more = realloc(*at, ((size_t)count + 1u) * size);

    if (more == NULL) {
        return NULL;
    }

    *at = more;
    return (char *)more + (size_t)count * size;
}

const struct fwconf_network *fwconf_known(const struct fwconf *c, const struct fw_network *n)
{
    uint32_t i;

    for (i = 0; i < c->networks; i++) {
        if (fw_same_network(&c->network[i].n, n)) {
            return &c->network[i];
        }
    }

    return NULL;
}

bool fwconf_network(struct fwconf *c, const struct fw_network *n, bool home)
{
    struct fwconf_network *into = (struct fwconf_network *)(uintptr_t)fwconf_known(c, n);

    if (into == NULL) {
        into = one_more(&c->network, c->networks, sizeof(*into));

        if (into == NULL) {
            return false;
        }

        into->n = *n;
        c->networks++;
    }

    into->home = home;
    return true;
}

bool fwconf_block(struct fwconf *c, struct net_addr a, bool blocked)
{
    struct net_addr *into;
    uint32_t i;

    for (i = 0; i < c->blocks; i++) {
        if (memcmp(&c->block[i], &a, sizeof(a)) == 0) {
            if (!blocked) {
                memmove(&c->block[i], &c->block[i + 1], (c->blocks - i - 1u) * sizeof(a));
                c->blocks--;
            }
            return true;
        }
    }

    if (!blocked) {
        return true;
    }

    into = one_more(&c->block, c->blocks, sizeof(*into));

    if (into == NULL) {
        return false;
    }

    *into = a;
    c->blocks++;
    return true;
}

const struct fwconf_program *fwconf_rule(const struct fwconf *c, const char *file)
{
    uint32_t i;

    for (i = 0; i < c->programs; i++) {
        if (strcmp(c->program[i].file, file) == 0) {
            return &c->program[i];
        }
    }

    return NULL;
}

/* A name that one line of the file can hold. */
static bool good_name(const char *file)
{
    size_t n = strlen(file), i;

    if (n == 0 || n >= FW_PROGRAM_MAX || file[0] == ' ' || file[n - 1] == ' ') {
        return false;
    }

    for (i = 0; i < n; i++) {
        if ((unsigned char)file[i] < 0x20u || file[i] == 0x7f) {
            return false;
        }
    }

    return true;
}

bool fwconf_program(struct fwconf *c, const char *file, uint32_t reach,
                    const struct net_addr *chosen, uint32_t count)
{
    struct fwconf_program *r = (struct fwconf_program *)(uintptr_t)fwconf_rule(c, file);
    struct net_addr *copy = NULL;

    if (!good_name(file) || reach > FW_ANYONE || count > FW_CHOSEN_MAX) {
        return false;
    }

    if (count > 0) {
        copy = malloc(count * sizeof(*copy));

        if (copy == NULL) {
            return false;
        }

        memcpy(copy, chosen, count * sizeof(*copy));
    }

    if (r == NULL) {
        r = one_more(&c->program, c->programs, sizeof(*r));

        if (r == NULL) {
            free(copy);
            return false;
        }

        memset(r, 0, sizeof(*r));
        strcpy(r->file, file);
        c->programs++;
    }

    free(r->chosen);
    r->chosen = copy;
    r->count = count;
    r->reach = reach;
    return true;
}

bool fwconf_address(const char *text, size_t length, struct net_addr *out)
{
    unsigned part = 0, value = 0, digits = 0;
    size_t i;

    for (i = 0; i <= length; i++) {
        if (i < length && text[i] >= '0' && text[i] <= '9') {
            value = value * 10u + (unsigned)(text[i] - '0');

            if (++digits > 3 || value > 255u) {
                return false;
            }
        } else if (digits > 0 && part < 4 && (i == length ? part == 3 : text[i] == '.')) {
            out->byte[part++] = (uint8_t)value;
            value = 0;
            digits = 0;
        } else {
            return false;
        }
    }

    return part == 4;
}

/* The next word of a line: up to a space, which is passed. */
static size_t word(const char **at, const char *end, const char **start)
{
    size_t n;

    *start = *at;

    while (*at < end && **at != ' ') {
        (*at)++;
    }

    n = (size_t)(*at - *start);

    while (*at < end && **at == ' ') {
        (*at)++;
    }

    return n;
}

static bool is(const char *w, size_t n, const char *text)
{
    return strlen(text) == n && memcmp(w, text, n) == 0;
}

/* Two hexadecimal digits, or -1. */
static int hex(const char *w)
{
    int value = 0, i;

    for (i = 0; i < 2; i++) {
        int c = w[i];

        if (c >= '0' && c <= '9') {
            value = value * 16 + c - '0';
        } else if (c >= 'a' && c <= 'f') {
            value = value * 16 + c - 'a' + 10;
        } else {
            return -1;
        }
    }

    return value;
}

static bool read_router(const char *w, size_t n, uint8_t router[6])
{
    size_t i;

    if (n != 17) {
        return false;
    }

    for (i = 0; i < 6; i++) {
        int v = hex(w + i * 3);

        if (v < 0 || (i < 5 && w[i * 3 + 2] != ':')) {
            return false;
        }

        router[i] = (uint8_t)v;
    }

    return true;
}

/* A Wi-Fi name in hexadecimal, since it may hold any byte. */
static bool read_name(const char *w, size_t n, struct fw_network *net)
{
    size_t i;

    if (n == 0 || n % 2 != 0 || n / 2 > FW_NAME_MAX) {
        return false;
    }

    for (i = 0; i < n / 2; i++) {
        int v = hex(w + i * 2);

        if (v < 0) {
            return false;
        }

        net->name[i] = (uint8_t)v;
    }

    net->length = (uint8_t)(n / 2);
    return true;
}

/*
 * `home cable ROUTER`, `home wifi ROUTER NAME` or `home vpn ADDRESS`, and the
 * same after `public`.
 */
static bool read_network(struct fwconf *c, bool home, const char *at, const char *end)
{
    struct fw_network n;
    struct net_addr inside;
    const char *w;
    size_t len = word(&at, end, &w);
    bool ok;

    memset(&n, 0, sizeof(n));

    if (is(w, len, "vpn")) {
        n.kind = FW_NET_VPN;
        n.length = 4;
        len = word(&at, end, &w);
        ok = fwconf_address(w, len, &inside);
        memcpy(n.name, inside.byte, 4);
    } else {
        n.kind = is(w, len, "cable") ? FW_NET_CABLE : is(w, len, "wifi") ? FW_NET_WIFI : FW_NET_NONE;
        len = word(&at, end, &w);
        ok = n.kind != FW_NET_NONE && read_router(w, len, n.router);

        if (ok && n.kind == FW_NET_WIFI) {
            len = word(&at, end, &w);
            ok = read_name(w, len, &n);
            at = end;           /* the name as a person reads it follows */
        }
    }

    return ok && at == end && fwconf_network(c, &n, home);
}

/* `program REACH [ADDRESS,ADDRESS] FILE`: the file last, since it may hold spaces. */
static bool read_program(struct fwconf *c, const char *at, const char *end)
{
    struct net_addr chosen[FW_CHOSEN_MAX];
    char file[FW_PROGRAM_MAX];
    uint32_t reach, count = 0;
    const char *w;
    size_t len = word(&at, end, &w);

    for (reach = 0; reach <= FW_ANYONE && !is(w, len, REACH[reach]); reach++) {
    }

    if (reach > FW_ANYONE) {
        return false;
    }

    if (reach == FW_CHOSEN) {
        len = word(&at, end, &w);

        while (len > 0 && !is(w, len, "-")) {
            const char *comma = memchr(w, ',', len);
            size_t one = comma != NULL ? (size_t)(comma - w) : len;

            if (count == FW_CHOSEN_MAX || !fwconf_address(w, one, &chosen[count++])) {
                return false;
            }

            w += one + (comma != NULL);
            len -= one + (comma != NULL);
        }
    }

    if (end == at || (size_t)(end - at) >= sizeof(file)) {
        return false;
    }

    memcpy(file, at, (size_t)(end - at));
    file[end - at] = '\0';
    return fwconf_program(c, file, reach, chosen, count);
}

static bool read_line(struct fwconf *c, const char *at, const char *end)
{
    struct net_addr a;
    const char *w;
    size_t len, i;

    if (at == end || *at == '#') {
        return true;
    }

    len = word(&at, end, &w);

    if (is(w, len, "home") || is(w, len, "public")) {
        return read_network(c, *w == 'h', at, end);
    }

    if (is(w, len, "program")) {
        return read_program(c, at, end);
    }

    if (is(w, len, "block")) {
        return fwconf_address(at, (size_t)(end - at), &a) && fwconf_block(c, a, true);
    }

    for (i = 0; i < SWITCH_COUNT; i++) {
        if (is(w, len, SWITCHES[i].word)) {
            bool on = is(at, (size_t)(end - at), "on");

            c->flags = on ? c->flags | SWITCHES[i].flag : c->flags & ~SWITCHES[i].flag;
            return on || is(at, (size_t)(end - at), "off");
        }
    }

    return false;
}

int fwconf_read(struct fwconf *c, const char *text, size_t length)
{
    const char *at = text, *end = text + length;
    int line = 1;

    for (; at < end; line++) {
        const char *stop = memchr(at, '\n', (size_t)(end - at));

        if (stop == NULL) {
            stop = end;
        }

        if (!read_line(c, at, stop)) {
            return line;
        }

        at = stop + 1;
    }

    return 0;
}

/* The longest line of each kind, with room to spare. */
#define HOME_LINE  160u
#define RULE_LINE  (FW_PROGRAM_MAX + 32u)
#define ADDR_TEXT   17u

static size_t put_address(char *into, struct net_addr a)
{
    return (size_t)sprintf(into, "%u.%u.%u.%u", a.byte[0], a.byte[1], a.byte[2], a.byte[3]);
}

char *fwconf_text(const struct fwconf *c, size_t *length)
{
    size_t room = 256u + (size_t)c->networks * HOME_LINE + (size_t)c->blocks * (ADDR_TEXT + 8u), n;
    uint32_t i, k;
    char *text;

    for (i = 0; i < c->programs; i++) {
        room += RULE_LINE + (size_t)c->program[i].count * ADDR_TEXT;
    }

    text = malloc(room);

    if (text == NULL) {
        return NULL;
    }

    n = (size_t)sprintf(text, "# The firewall. A program is for nobody, chosen computers, "
                              "the local network or anyone.\n");

    for (i = 0; i < SWITCH_COUNT; i++) {
        n += (size_t)sprintf(text + n, "%s %s\n", SWITCHES[i].word,
                             (c->flags & SWITCHES[i].flag) != 0 ? "on" : "off");
    }

    for (i = 0; i < c->networks; i++) {
        const struct fw_network *h = &c->network[i].n;
        const char *is_home = c->network[i].home ? "home" : "public";
        const uint8_t *r = h->router;

        if (h->kind == FW_NET_VPN) {
            n += (size_t)sprintf(text + n, "%s vpn %u.%u.%u.%u\n", is_home, h->name[0], h->name[1],
                                 h->name[2], h->name[3]);
            continue;
        }

        n += (size_t)sprintf(text + n, "%s %s %02x:%02x:%02x:%02x:%02x:%02x", is_home,
                             h->kind == FW_NET_WIFI ? "wifi" : "cable",
                             r[0], r[1], r[2], r[3], r[4], r[5]);

        if (h->kind == FW_NET_WIFI) {
            text[n++] = ' ';

            for (k = 0; k < h->length; k++) {
                n += (size_t)sprintf(text + n, "%02x", h->name[k]);
            }

            text[n++] = ' ';

            for (k = 0; k < h->length; k++) {
                text[n++] = h->name[k] >= 0x20 && h->name[k] != 0x7f ? (char)h->name[k] : '?';
            }
        }

        text[n++] = '\n';
    }

    for (i = 0; i < c->programs; i++) {
        const struct fwconf_program *p = &c->program[i];

        n += (size_t)sprintf(text + n, "program %s ", REACH[p->reach]);

        if (p->reach == FW_CHOSEN) {
            for (k = 0; k < p->count; k++) {
                n += put_address(text + n, p->chosen[k]);
                text[n++] = k + 1u < p->count ? ',' : ' ';
            }

            if (p->count == 0) {
                n += (size_t)sprintf(text + n, "- ");
            }
        }

        n += (size_t)sprintf(text + n, "%s\n", p->file);
    }

    for (i = 0; i < c->blocks; i++) {
        n += (size_t)sprintf(text + n, "block ");
        n += put_address(text + n, c->block[i]);
        text[n++] = '\n';
    }

    *length = n;
    return text;
}

uint64_t fwconf_rules(const struct fwconf *c, const struct net_addr *more, uint32_t extra,
                      void *into, uint64_t room)
{
    struct fw_rules *head = into;
    struct fw_network *home;
    struct fw_program *program;
    struct net_addr *chosen;
    uint32_t i, all = 0, homes = 0;
    uint64_t bytes;

    for (i = 0; i < c->networks; i++) {
        homes += c->network[i].home;
    }

    for (i = 0; i < c->programs; i++) {
        all += c->program[i].count;
    }

    bytes = fw_rules_bytes(homes, c->programs, all, c->blocks + extra);

    if (bytes > room) {
        return bytes;
    }

    memset(into, 0, (size_t)bytes);
    head->magic = FW_RULES_MAGIC;
    head->flags = c->flags;
    head->homes = homes;
    head->programs = c->programs;
    head->chosen = all;
    head->blocked = c->blocks + extra;

    home = (struct fw_network *)(void *)(head + 1);
    program = (struct fw_program *)(void *)(home + homes);
    chosen = (struct net_addr *)(void *)(program + c->programs);

    for (i = 0; i < c->networks; i++) {
        if (c->network[i].home) {
            *home++ = c->network[i].n;
        }
    }

    for (i = 0, all = 0; i < c->programs; i++) {
        const struct fwconf_program *p = &c->program[i];

        memcpy(program[i].file, p->file, sizeof(p->file));
        program[i].reach = p->reach;
        program[i].first = all;
        program[i].count = p->count;

        if (p->count > 0) {
            memcpy(chosen + all, p->chosen, p->count * sizeof(*chosen));
        }

        all += p->count;
    }

    chosen += all;

    if (c->blocks > 0) {
        memcpy(chosen, c->block, c->blocks * sizeof(*chosen));
    }

    if (extra > 0) {
        memcpy(chosen + c->blocks, more, extra * sizeof(*chosen));
    }

    return bytes;
}
