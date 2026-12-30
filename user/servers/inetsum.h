/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SERVERS_INETSUM_H
#define KOSMOS_SERVERS_INETSUM_H

/*
 * The internet's checksums, for the network stack (`net.c`) and its probe
 * (`netprobe.c`).
 */

#include <stdint.h>

#include "bytes.h"

/* `sum` and `length` bytes as 16-bit words, folded and complemented. An odd
 * length is padded with a zero byte on the right. */
static inline uint16_t inet_sum(uint32_t sum, const uint8_t *data, unsigned length)
{
    unsigned i;

    for (i = 0; i + 1 < length; i += 2) {
        sum += get_be16(data + i);
    }

    if ((length & 1u) != 0) {
        sum += (uint32_t)data[length - 1] << 8;
    }

    while ((sum >> 16) != 0) {
        sum = (sum & 0xffffu) + (sum >> 16);
    }

    return (uint16_t)(~sum & 0xffffu);
}

/* RFC 1071's checksum. Run over bytes that hold their own, it gives zero. */
static inline uint16_t inet_checksum(const uint8_t *data, unsigned length)
{
    return inet_sum(0, data, length);
}

/* TCP's, which covers the two addresses, the protocol and the length too. */
static inline uint16_t inet_tcp_checksum(const uint8_t src[4], const uint8_t dst[4],
                                         const uint8_t *segment, unsigned length)
{
    uint32_t sum = 6u + length;

    sum += (uint32_t)get_be16(src) + get_be16(src + 2);
    sum += (uint32_t)get_be16(dst) + get_be16(dst + 2);
    return inet_sum(sum, segment, length);
}

#endif
