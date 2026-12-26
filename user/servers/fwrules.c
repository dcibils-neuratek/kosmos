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
