/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/* The readers of `worlds.c`, for `readers.c`'s list. */
#ifndef KOSMOS_BROKEN_WORLDS_H
#define KOSMOS_BROKEN_WORLDS_H

#include <stddef.h>
#include <stdint.h>

void kfs_disk(const uint8_t *in, size_t n);
void tls_client(const uint8_t *in, size_t n);
void tls_server(const uint8_t *in, size_t n);
void pdf_page(const uint8_t *in, size_t n);
void pdf_font(const uint8_t *in, size_t n);
void net_stack(const uint8_t *in, size_t n);

/* A good input for `net_stack`: what happens to it in a talk with a far end. */
size_t net_make(const uint8_t **bytes);

#endif
