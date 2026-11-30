<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# libwebp, vendored

libwebp 1.6.0 (30 June 2025), at commit `4fa2191` of
<https://chromium.googlesource.com/webm/libwebp>, the checkout W5a fetches
into `build/upstream/libwebp` (`docs/w5.md`). Only what decoding needs is
here, copied byte for byte, with the release's `COPYING`, `PATENTS` and
`AUTHORS` beside it:

- `src/dec/`: every file;
- `src/demux/`: `anim_decode.c` and `demux.c`, for an animation's first
  frame;
- `src/utils/`: `bit_reader_utils`, `color_cache_utils`, `filters_utils`,
  `huffman_utils`, `palette`, `quant_levels_dec_utils`, `rescaler_utils`,
  `random_utils`, `thread_utils` and `utils`, and every header;
- `src/dsp/`: the decoder's C, SSE2, SSE4.1, AVX2 and NEON files, and
  every header;
- `src/webp/`: every public header (the decoder's own files include
  `encode.h` and `mux.h` too).

51 `.c` files in all. The gfx kit calls it from
`user/kits/gfx/webp_decode.c` (`docs/pictures.md`).

**Built without `WEBP_USE_THREAD`**, always: that is what keeps
`pthread_create` out of `init.elf`, and the check after the `posixtest.elf`
rule in the `Makefile` says so if it ever comes back. Upstream code is
built with `-w`: it is not ours to make `-Werror`-clean.
