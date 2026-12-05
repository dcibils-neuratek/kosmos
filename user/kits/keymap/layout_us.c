/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The US layout, carried in the image for the console server
 * (`user/servers/console.c`, docs/keys.md K2): `build/keys/us.keys`, which
 * tools/xkb2keys.py made from xkeyboard-config's `us(basic)`, between two
 * labels in .rodata. The console parses it once at start with
 * `keymap_parse`, so the bytes here are the same file a test reads, and
 * nothing is written twice.
 */

#ifndef KEYMAP_US_FILE
#error "KEYMAP_US_FILE names build/keys/us.keys; the Makefile defines it"
#endif

__asm__(".section .rodata\n"
        ".balign 4\n"
        ".global keymap_builtin_us\n"
        "keymap_builtin_us:\n"
        ".incbin \"" KEYMAP_US_FILE "\"\n"
        ".global keymap_builtin_us_end\n"
        "keymap_builtin_us_end:\n"
        ".previous\n");
