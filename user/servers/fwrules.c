/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#include "fwrules.h"

#include <stddef.h>
#include <string.h>

static uint32_t word(const uint8_t a[4])
{
    return (uint32_t)a[0] << 24 | (uint32_t)a[1] << 16 | (uint32_t)a[2] << 8 | a[3];
}

bool fw_local(const uint8_t from[4], const uint8_t address[4], const uint8_t mask[4])
{
    uint32_t f = word(from), a = word(address), m = word(mask);
    uint32_t host = f & ~m;

    if (m == 0 || f == a || (f & m) != (a & m)) {
        return false;
    }

    /* A network of one or two machines has no first and last to leave out. */
    return ~m <= 1u || (host != 0 && host != ~m);
}

static unsigned set_of(uint16_t port, const uint8_t to[4], uint16_t to_port)
{
    uint32_t h = word(to) ^ ((uint32_t)port << 16 | to_port);

    h *= 0x9e3779b1u;
    return (h >> 16) % FW_FLOW_SETS;
}

static bool is(const struct fw_flow *w, uint16_t port, const uint8_t to[4], uint16_t to_port)
{
    return w->at != 0 && w->port == port && w->to_port == to_port && memcmp(w->to, to, 4) == 0;
}

void fw_sent(struct fw_flows *f, uint16_t port, const uint8_t to[4], uint16_t to_port,
             uint64_t now)
{
    struct fw_flow *set = f->set[set_of(port, to, to_port)];
    struct fw_flow *into = &set[0];
    unsigned i;

    for (i = 0; i < FW_FLOW_WAYS; i++) {
        if (is(&set[i], port, to, to_port)) {
            set[i].at = now;
            return;
        }
        if (set[i].at < into->at) {
            into = &set[i];
        }
    }

    into->at = now;
    into->port = port;
    into->to_port = to_port;
    memcpy(into->to, to, 4);
}

bool fw_expected(const struct fw_flows *f, uint16_t port, const uint8_t from[4],
                 uint16_t from_port, uint64_t now, uint64_t within)
{
    const struct fw_flow *set = f->set[set_of(port, from, from_port)];
    unsigned i;

    for (i = 0; i < FW_FLOW_WAYS; i++) {
        if (is(&set[i], port, from, from_port)) {
            return now - set[i].at <= within;
        }
    }

    return false;
}

void fw_forget(struct fw_flows *f, uint16_t port)
{
    unsigned s, i;

    for (s = 0; s < FW_FLOW_SETS; s++) {
        for (i = 0; i < FW_FLOW_WAYS; i++) {
            if (f->set[s][i].port == port) {
                f->set[s][i].at = 0;
            }
        }
    }
}

enum fw_room fw_half_open(unsigned all, unsigned same, unsigned most)
{
    if (same >= FW_SAME_MAX) {
        return FW_REFUSE;
    }

    return all < most ? FW_ROOM : FW_REPLACE;
}

uint64_t fw_rules_bytes(uint32_t homes, uint32_t programs, uint32_t chosen, uint32_t blocked)
{
    return sizeof(struct fw_rules) + (uint64_t)homes * sizeof(struct fw_network)
         + (uint64_t)programs * sizeof(struct fw_program)
         + ((uint64_t)chosen + blocked) * sizeof(struct net_addr);
}

bool fw_open(struct fw_table *t, const void *at, uint64_t bytes)
{
    struct fw_rules head;
    const uint8_t *p = at;
    uint32_t i;

    if (bytes < sizeof(head)) {
        return false;
    }

    memcpy(&head, p, sizeof(head));

    if (head.magic != FW_RULES_MAGIC
        || fw_rules_bytes(head.homes, head.programs, head.chosen, head.blocked) > bytes) {
        return false;
    }

    p += sizeof(head);
    t->flags = head.flags;
    t->homes = head.homes;
    t->programs = head.programs;
    t->blocked = head.blocked;
    t->home = (const struct fw_network *)(const void *)p;
    p += head.homes * sizeof(struct fw_network);
    t->program = (const struct fw_program *)(const void *)p;
    p += head.programs * sizeof(struct fw_program);
    t->chosen = (const struct net_addr *)(const void *)p;
    t->block = t->chosen + head.chosen;

    for (i = 0; i < t->programs; i++) {
        const struct fw_program *r = &t->program[i];

        if (r->reach > FW_ANYONE || r->file[FW_PROGRAM_MAX - 1] != '\0'
            || (uint64_t)r->first + r->count > head.chosen) {
            return false;
        }
    }

    return true;
}

bool fw_same_network(const struct fw_network *a, const struct fw_network *b)
{
    return a->kind == b->kind && a->length == b->length && a->length <= FW_NAME_MAX
        && memcmp(a->router, b->router, sizeof(a->router)) == 0
        && memcmp(a->name, b->name, a->length) == 0;
}

bool fw_home(const struct fw_table *t, const struct fw_network *n)
{
    uint32_t i;

    for (i = 0; t != NULL && n->kind != FW_NET_NONE && i < t->homes; i++) {
        if (fw_same_network(&t->home[i], n)) {
            return true;
        }
    }

    return false;
}

static bool among(const struct net_addr *list, uint32_t count, const uint8_t a[4])
{
    uint32_t i;

    for (i = 0; i < count; i++) {
        if (memcmp(list[i].byte, a, 4) == 0) {
            return true;
        }
    }

    return false;
}

/* What stops everything from `from`, whatever it wants. FW_YES when nothing. */
static uint32_t stops_all(const struct fw_table *t, const uint8_t from[4], bool home)
{
    if (t == NULL || (t->flags & FW_CUT) != 0) {
        return FW_WHY_CLOSED;
    }

    if (among(t->block, t->blocked, from)) {
        return FW_WHY_BLOCKED;
    }

    return home ? FW_YES : FW_WHY_PUBLIC;
}

static bool decides(const struct fw_table *t)
{
    return t == NULL || (t->flags & (FW_ON | FW_CUT)) != 0;
}

uint32_t fw_reach(const struct fw_table *t, const char *program, const uint8_t from[4],
                  bool home, bool near)
{
    const struct fw_program *rule = NULL;
    uint32_t why, i;

    if (!decides(t)) {
        return FW_YES;
    }

    why = stops_all(t, from, home);

    if (why != FW_YES) {
        return why;
    }

    for (i = 0; i < t->programs && rule == NULL; i++) {
        if (strcmp(t->program[i].file, program) == 0) {
            rule = &t->program[i];
        }
    }

    switch (rule != NULL ? rule->reach : FW_LOCAL) {
    case FW_ANYONE:
        return FW_YES;
    case FW_LOCAL:
        return near ? FW_YES : FW_WHY_OUTSIDE;
    case FW_CHOSEN:
        return among(t->chosen + rule->first, rule->count, from) ? FW_YES : FW_WHY_CHOSEN;
    default:
        return FW_WHY_NOBODY;
    }
}

uint32_t fw_ping(const struct fw_table *t, const uint8_t from[4], bool home, bool near)
{
    uint32_t why;

    if (!decides(t)) {
        return FW_YES;
    }

    why = stops_all(t, from, home);

    if (why != FW_YES) {
        return why;
    }

    if ((t->flags & FW_PING) == 0) {
        return FW_WHY_NOBODY;
    }

    return near ? FW_YES : FW_WHY_OUTSIDE;
}

static bool same_text(const char *a, const char *b)
{
    return strncmp(a, b, FW_PROGRAM_MAX - 1) == 0;
}

void fw_stopped(struct fw_stops *t, const uint8_t from[4], uint32_t why, const char *program,
                uint16_t port, uint64_t now)
{
    struct fw_stop_row *into = &t->row[0];
    uint32_t i;

    for (i = 0; i < FW_STOPS; i++) {
        struct fw_stop_row *r = &t->row[i];

        if (r->at != 0 && r->s.why == why && memcmp(r->s.from.byte, from, 4) == 0
            && same_text(r->s.program, program)) {
            into = r;
            break;
        }
        if (r->at < into->at) {
            into = r;
        }
    }

    if (i == FW_STOPS) {
        memset(into, 0, sizeof(*into));
        into->s.id = ++t->next;
        into->s.why = why;
        memcpy(into->s.from.byte, from, 4);
        strncpy(into->s.program, program, FW_PROGRAM_MAX - 1);
    }

    into->at = now;
    into->s.count++;
    into->s.port = port;

    for (i = 0; i < into->s.ports; i++) {
        if (into->tried[i] == port) {
            return;
        }
    }

    if (port != 0 && into->s.ports < FW_STOP_PORTS) {
        into->tried[into->s.ports++] = port;
    }
}
