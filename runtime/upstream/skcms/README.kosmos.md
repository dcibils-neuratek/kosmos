<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# skcms, vendored

skcms at revision `4992fb146a833f58d0ad5a88d21e8a1768a70370` of
<https://skia.googlesource.com/skcms>, the copy WebKitGTK 2.54.2 carries in
`Source/ThirdParty/skia/modules/skcms` (`docs/w4.md`). Copied byte for
byte, with its `LICENSE`, `README.chromium` and `version.sha1` beside it:
`skcms.h`, `skcms.cc` and every file of `src/`.

The Picture Kit (`user/kits/picture/picture.c`, `docs/photoedit.md` P2)
reads a picture's ICC profile with it and converts the pixels to sRGB. It
is here rather than taken from WebKit's checkout so that `media.elf` and
`test_picture` build without fetching a browser.

**Built with `SKCMS_FORCE_BASELINE`, `SKCMS_DISABLE_HSW` and
`SKCMS_DISABLE_SKX`**: only the baseline transform,
`src/skcms_TransformBaseline.cc`, is compiled, and no processor is asked
what it has - which also leaves out the one function-local static that
would have needed `__cxa_guard_acquire`. The
Haswell and AVX-512 paths use YMM and ZMM registers, and whether a Kosmos
thread may use those is the kernel's lazy FP save to answer, not a library's
(`roadmap.md` 6zv). A profile is converted once per row of a picture being
opened, so the baseline is enough. Upstream code is built with `-w`: it is
not ours to make `-Werror`-clean.
