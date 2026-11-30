<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# GIF and WebP pictures, and what HEIC would take

*Part of daily-driver item (9), other people's files (`roadmap.md`, *A
daily driver*; `state.md`, the 18 November order). Written by a lane on
29 November 2026 alongside the code, and built into the image in 0.12.160
(`testing.md` 18.1067): libwebp vendored, the host test natively and
through Rosetta, and `x86-gifwebp` reading both in the machine.*

## In short

Photo, Tracker's previews and anything else that opens a picture through
`pictures.lua` now open GIF and WebP as well as PNG and JPEG. A GIF shows
its first frame. A WebP shows whole, lossy or lossless, with or without
alpha, and an animated one shows its first frame composed on its canvas.

No new decoder was written. GIF comes from stb_image, which the system
image already carries for JPEG and which had GIF compiled out. WebP comes
from libwebp 1.6.0, the release W5a fetched for WebKit. Its decoding files
turn out to need nothing of the POSIX layer once threads are off, so they
can go into the system image as they are.

`photoedit.md` left one question open: "whether W5's libraries could link
into the system image without the POSIX layer". For libwebp's decoder the
answer is yes. Compiled with the userland's own flags for both
processors, it needs only `malloc`, `calloc`, `free`, `memcmp`, `memcpy`,
`memmove`, `memset` and `qsort`, and the image's libc has every one of
them.

## What a person can do

- Open a `.gif` or a `.webp` in Photo (once its `opens` line names them,
  below), and see one in Tracker's preview and the Open window's.
- See the two kinds in Preferences' File types page, in the Pictures
  group, as "GIF picture" and "WebP picture".
- Get a sentence when a file is broken: "the file stops before the picture
  does" for a truncated WebP, and "larger than this system will decode"
  for anything over 8192 pixels a side, refused from its header before any
  memory is asked for.

## The doors

| Who calls | Door | What it is |
|---|---|---|
| Lua, by a file's name | `pictures.lua` | `gif` and `webp` in `DECODERS`, and `image/gif` and `image/webp` in a cover's `MIMES` |
| Lua, by format | `gfx.gif(bytes)`, `gfx.webp(bytes)`, and both again as `(address, length)` | `user/kits/gfx/formats.c`, beside `gfx.png` and `gfx.jpeg` |
| Lua, by the bytes | `gfx.picture(bytes)` returns a surface and its kind | the same file. Meant for bytes whose name cannot be trusted: a mail's attachment, a page's picture, a song's cover |
| C, any thread | `gfx_gif_decode_into`, `gfx_webp_decode_into`, `gfx_picture_decode_into`, `gfx_picture_kind`, and the plain `gfx_gif_decode` and `gfx_webp_decode` | `picture_decode.h`, the same shape as PNG's and JPEG's: a `room` callback, rows at a pitch, nothing failing once `room` has answered |

The file types table (`filetypes.lua`) has the two names and the Pictures
group. Its MIME table already had `image/gif` and `image/webp`.

## Why these decoders

**GIF: stb_image's.** GIF is LZW and a palette, small enough to write here
the way PNG was written. But the tree already holds a GIF decoder, compiled
out: `stb_impl.c` instantiates stb_image with `STBI_ONLY_JPEG`, and adding
`STBI_ONLY_GIF` beside it turns stb's GIF on in the same instance. Writing
a second decoder next to one that is already in the image is the copy the
kits premise calls a defect. stb gives the first frame on the whole
canvas, interlaced or not, with the frame's transparency, and that is what
a viewer and a preview show. `gfx.jpeg` still checks for JPEG's own
`FF D8` before it calls stb, so turning GIF on does not make the JPEG
decoder accept GIFs.

WebKit has its own GIF reader, Mozilla's `GIFImageReader`, in C++ inside
`webkit.elf`. The system image cannot reach it. That is the same split PNG
already has, and `photoedit.md` records it as a known defect, not a new one.
giflib is not in the tree.

**WebP: libwebp's.** WebP is VP8 intra frames, an arithmetic coder, a
lossless format with four transforms and a colour cache, and alpha in
either. That is the argument for vendoring JPEG, only stronger. libwebp
1.6.0 is already fetched and held to its tag's commit (`4fa2191`,
`tools/upstream.py`). WebKit and Skia decode with it, and the Picture Kit
in `photoedit.md` is planned on it. So the system image and JetSki read a
WebP with the same source.

**Built a second way.** W5a's `libwebp.a` is built by libwebp's own CMake
against the POSIX layer, with `WEBP_USE_THREAD`. The system image may not
link that layer, and the Makefile checks that `init.elf` has no
`pthread_create`. So the decoding files are compiled into the gfx kit with
the userland's flags and no `HAVE_CONFIG_H` and no `WEBP_USE_THREAD`, and
are not modified. Their vector code stays on, as W5a's does. On AArch64,
`__aarch64__` turns NEON on. On x86-64, SSE2 is the baseline, and SSE4.1
and AVX2 are compiled into their own files and chosen at run time by
libwebp's `cpuid` and `xgetbv`. The kernel enables AVX state through XSAVE
where the processor has it (`arch/x86_64/fp.c`), so the AVX2 path is safe
to take.

**One WebP at a time in a process.** Without threads, libwebp guards its
first-use table setup (`WEBP_DSP_INIT`) with a plain flag written after
the function pointers are. On AArch64 another core can see those stores in
a different order: the flag set and a pointer still empty. So
`webp_decode.c` takes one lock around libwebp's work: `kosmos_lock` in the
system, a pthread mutex on the host. The copy into the caller's memory and
the `room` call happen after the lock is released. Nothing decodes WebPs
on two threads today. Flight's terrain is PNG and JPEG, and a window
decodes on its one Lua thread, so the lock costs nothing yet.

**Nothing fails once `room` has answered.** `picture_decode.h` promises
this. A WebP can be found broken halfway down, so libwebp decodes into its
own memory first and only a whole picture is copied into the caller's: one
`memcpy` a row, since `MODE_BGRA` is a `0xAARRGGBB` word on a
little-endian machine (`MODE_ARGB` on a big-endian one).

**The size is read before anything is decoded.** JPEG and GIF now ask
`stbi_info_from_memory` for the header first, and WebP asks
`WebPGetFeatures`. A file that claims 60,000 pixels a side is refused
before any decoder allocates for it. Until now JPEG was refused only
after stb had decoded it, and a GIF's canvas size is two bytes anyone can
write. The limit is `GFX_PICTURE_MAX`, now in the header so all four
decoders share it.

## Animation

**The first frame, and no more, for now.** Photo has no timer and no
frames in its design (`photo.lua`, and `photoedit.md` lists "an
animation timeline" under *Others*). What each format would need:

- **WebP** has it already. `webp_decode.c` uses libwebp's
  `WebPAnimDecoder`, which composes each frame with its blending and
  disposal and gives a timestamp. Playing an animation is a door that keeps
  the decoder between calls and hands back the next canvas: `gfx.webp_frames`
  or similar, a few dozen lines.
- **GIF** does not. stb's only animated call, `stbi_load_gif_from_memory`,
  decodes every frame into one allocation. A 200-frame GIF of 500 by 500
  would be 200 MB. Animated GIFs are the day a GIF decoder of our own is
  worth its afternoon: LZW, the disposal modes and a frame at a time. Then
  stb's GIF goes out again and that decoder is the one door.

## HEIC: the first route chosen, not built

Diego, 30 November 2026: "Go ahead with your recommendations". The first
of the three ways below, FFmpeg's `hevc` in the Media Kit, is chosen. It
is not built yet. Where the decoding runs - a viewer in `media.elf`, or
`media.elf` decoding for the system image - is not decided by that and
stays open, as the first way says.

A HEIC is a HEIF file: an ISO media container, the same box structure as
MP4 (`ftyp heic`, `meta`, `iinf`, `iloc`, `iprp`/`ipco` with `hvcC` and
`ispe`). It holds HEVC (H.265) intra frames, almost always as a `grid` of
512 by 512 tiles that the reader puts together. Rotation and mirroring
(`irot`, `imir`), a colour profile or `nclx`, often 10 bits a channel, an
optional alpha plane as an auxiliary image, EXIF, and a thumbnail are all
part of what a phone writes.

What the tree has and lacks:

- **No HEVC decoder is built.** The Media Kit's FFmpeg 9.0.2
  (`tools/w5_build.py`, `FFMPEG`) enables `libdav1d, vp9, vp8, h264` and
  audio, and not `hevc`.
- **FFmpeg 9.0.2's `mov` demuxer already reads HEIF items**, tile grids
  included: `libavformat/mov.c` builds an `AV_STREAM_GROUP_PARAMS_TILE_GRID`
  stream group from `iloc` and `grid`. The `mov` demuxer is already
  enabled.
- **libavif** (W5f) reads the same container for AV1 pictures. It cannot
  read HEVC.
- **libheif and libde265** are what `photoedit.md` names for the Picture
  Kit. Neither is in the tree. Both are C++, and libde265 would be a second
  HEVC decoder next to FFmpeg's once FFmpeg's is turned on.

Three ways, in the order I would recommend:

1. **FFmpeg's, in the Media Kit.** Add `hevc` to `--enable-decoder` and
   `--enable-parser` (Video gains H.265 films at the same time). Then add
   `media_picture_at` or similar: open the file with the `mov` demuxer,
   take the tile-grid stream group, decode each tile with `hevc`, place the
   tiles, and convert YUV to ARGB through gfx's `yuv.c`, which already does
   it for film. Apply `irot`/`imir`. That is one HEVC decoder in the tree,
   one container reader, and no C++. The cost is where it runs: the Media
   Kit is in `media.elf`, with the POSIX layer and FFmpeg's threads. Photo
   and Tracker are in the system image, so a HEIC would either open in a
   viewer that runs in `media.elf`, or be decoded by `media.elf` for the
   system image, the way `video.open` already refuses in the system image
   and names `media`. That choice is Diego's.
2. **libheif with FFmpeg's `hevc` as its decoder plugin.** libheif can use
   FFmpeg for HEVC, so there is still one HEVC decoder, and libheif adds
   everything around the picture (alpha, depth, thumbnails, the HEIF
   writer Paint wants). It is C++, so it lives in the family image, which
   suits the Picture Kit and not the system image.
3. **libheif with libde265**, as `photoedit.md` has it. Simplest to bring
   up, but a second HEVC decoder.

None of the three puts HEIC in the system image the way WebP went in.
FFmpeg's `libavcodec` built freestanding and without threads has not been
tried, and it wants far more of libc than libwebp does: `av_log`'s stdio,
the maths library, `pthread` unless disabled. That is the one thing worth
measuring first if HEIC should open in Photo without leaving the system
image.

## The host test

`tools/test_picture_formats.c` is one file built as two programs, because
the reference libwebp and the libwebp under test define the same names and
cannot be linked into one program.

- **The maker** (`-DPICTURE_FORMATS_MAKER`), linked against W5a's host
  `libwebp.a`, `libwebpmux.a`, `libwebpdemux.a`, `libsharpyuv.a` and
  macOS's ImageIO, writes the pictures and their references into a
  directory under `build/host/`. It writes the GIFs with an LZW encoder of
  its own, nine-bit codes only, which shares nothing with stb's decoder.
  It writes the WebPs with libwebp's encoder. Every picture is a pattern
  computed in the file, so nothing is downloaded and `tools/testdata/` was
  not needed. Beside each picture: `.known` (the pixels it was made from,
  where the format keeps them exactly: every GIF and lossless WebP), `.lib`
  (W5a's libwebp, built by CMake with threads, decoding the same file) and
  `.mac` (macOS's own decoder).
- **The test** is linked against `picture_decode.c`, `webp_decode.c`, stb
  with `-DSTBI_ONLY_GIF`, and libwebp's decoding files compiled exactly as
  proposed for the system image. It holds each picture to `.known` and
  `.lib` to the word, and to `.mac` to the word for a GIF and within 3 for
  a lossy WebP. It decodes each one again into rows wider than the picture
  and checks the padding is untouched. It checks each refusal's code and
  sentence, and that no memory was asked for. It checks the format told by
  the bytes alone. Then eight threads decode nine of the pictures twenty
  rounds each, and every answer must match one thread's.

The pictures: GIFs plain (200 colours), with a transparent index,
interlaced, with only a local palette, animated with three frames (the
second smaller and offset), a first frame offset on a larger canvas, 1 by
1, and 300 by 200. WebPs lossless with alpha, lossless opaque, lossy,
lossy with alpha, 1 by 1, 17 by 9, a 1920 by 1080 lossy photograph-sized
one, a 9000-wide lossless one to be refused, and a three-frame animation.
Also libwebp's own `examples/test.webp`, read from W5a's checkout and not
copied.

**Result, on this Mac, 29 November 2026:**

```
arm64 (NEON):           203 checks, 0 failed
x86_64 under Rosetta:   203 checks, 0 failed  (SSE2, SSE4.1 by cpuid)
every GIF and WebP:     0 words differ from macOS's decoder
8 threads x 20 rounds:  0 differed
w-photo.webp, 1920x1080 lossy, 1.2 MB:  49 ms arm64, 56 ms x86_64 (Rosetta)
g-large.gif, 300x200:                   0.25 ms
```

**Control:** `KOSMOS_PICTURE_FORMATS_BREAK=1` flips one word, alpha and
red, in the middle of every reference. The run then fails on all 16
pictures (34 checks) and exits 1. It passes again without the variable.

The existing `test_picture_decode` still passes, 236 of 236, both with
`stb_impl.c` as it is and with `STBI_ONLY_GIF` added, against the changed
`picture_decode.c` (the JPEG path now shares its copy with GIF and reads
the header first).

The decoding files and the three new gfx files were also compiled with
`x86_64-elf-gcc` and `aarch64-elf-gcc` using the userland's flags
(`-ffreestanding`, `-Werror` on ours, `-DKOSMOS_USER`). Both compile
clean. libwebp's part is 282 KB of code on x86-64 (it carries SSE2, SSE4.1
and AVX2 variants) and 154 KB on AArch64. That is what every image linking
the gfx kit grows by.

How it was built, by hand:

```sh
O=build/host/picture-formats; W=build/upstream/libwebp
# the maker
cc -std=c11 -O2 -Wall -Wextra -DPICTURE_FORMATS_MAKER -Ibuild/w5/host/install/include \
   tools/test_picture_formats.c build/w5/host/install/lib/libwebpmux.a \
   build/w5/host/install/lib/libwebpdemux.a build/w5/host/install/lib/libwebp.a \
   build/w5/host/install/lib/libsharpyuv.a \
   -framework ApplicationServices -framework ImageIO -framework CoreFoundation -o $O/maker
$O/maker $O/pictures
# the test: each file in WEBP_DEC_SRCS (below) compiled with
#   cc [-arch x86_64] -std=c11 -O2 -DNDEBUG -I$W -I$W/src
#   (-DWEBP_HAVE_SSE41 -DWEBP_HAVE_AVX2 on x86-64, -msse4.1 on *_sse41.c, -mavx2 on *_avx2.c),
# stb_impl.c with -DSTBI_ONLY_GIF, miniz.c, and then
cc -std=c11 -O2 -D_DEFAULT_SOURCE -Wall -Wextra -Werror $(MINIZ_FLAGS) \
   -Iuser -Iuser/include -Iuser/kits/gfx -Iuser/kits/compress -Iruntime/upstream/stb \
   -Iruntime/upstream/miniz -I$W/src tools/test_picture_formats.c user/kits/gfx/picture_decode.c \
   user/kits/gfx/webp_decode.c user/kits/compress/gzip.c stb.o miniz.o <libwebp objects> -lpthread
$O/arm64/test_picture_formats $O/pictures
```

## For the main session (folded in, 0.12.160)

The lane touched no `Makefile`, `stb_impl.c`, `photo.lua` or `LICENSE`.
These are what wiring it needs:

1. **Vendor libwebp's decoding files** into `runtime/upstream/libwebp/`,
   unmodified, from W5a's checkout at `4fa2191`, the way stb and miniz sit
   there. That way the system image never depends on a fetch.

   ```sh
   W=build/upstream/libwebp; D=runtime/upstream/libwebp
   mkdir -p $D/src/dec $D/src/demux $D/src/dsp $D/src/utils $D/src/webp
   cp $W/COPYING $W/PATENTS $W/AUTHORS $D/
   cp $W/src/dec/*.c $W/src/dec/*.h $D/src/dec/
   cp $W/src/demux/anim_decode.c $W/src/demux/demux.c $D/src/demux/
   cp $W/src/dsp/*.h $D/src/dsp/
   cp $W/src/webp/decode.h $W/src/webp/demux.h $W/src/webp/types.h \
      $W/src/webp/mux_types.h $W/src/webp/format_constants.h $D/src/webp/
   for f in bit_reader_utils color_cache_utils filters_utils huffman_utils palette \
            quant_levels_dec_utils rescaler_utils random_utils thread_utils utils; do
     cp $W/src/utils/$f.c $D/src/utils/; done
   cp $W/src/utils/*.h $D/src/utils/
   for f in alpha_processing cpu dec dec_clip_tables filters lossless rescaler upsampling yuv \
            alpha_processing_sse2 dec_sse2 filters_sse2 lossless_sse2 rescaler_sse2 upsampling_sse2 yuv_sse2 \
            alpha_processing_sse41 dec_sse41 lossless_sse41 upsampling_sse41 yuv_sse41 lossless_avx2 \
            alpha_processing_neon dec_neon filters_neon lossless_neon rescaler_neon upsampling_neon yuv_neon; do
     cp $W/src/dsp/$f.c $D/src/dsp/; done
   ```

   With a `README.kosmos.md` beside it saying the release, the commit, the
   file list, and that it is built without `WEBP_USE_THREAD`. In `LICENSE`,
   libwebp's entry moves from "Not in the tree ... Only picturetest.elf" to
   `runtime/upstream/libwebp/COPYING` and `PATENTS`, in the system image.
   The About window's list follows `LICENSE`.

2. **The Makefile**:
   - `USER_SRCS`: `user/kits/gfx/webp_decode.c` and
     `user/kits/gfx/formats.c` beside `jpeg.c`, and the 51 libwebp files
     as `WEBP_DEC_SRCS` (the list in item 1: `src/dec/*.c`, the two demux
     files, the ten utils, the dsp files).
   - Flags for those objects only: `-Iruntime/upstream/libwebp
     -Iruntime/upstream/libwebp/src -DNDEBUG -w`, the `-w` because
     upstream code is not ours to make `-Werror`-clean (`-Wextra` warns on
     it). On x86-64 add `-DWEBP_HAVE_SSE41 -DWEBP_HAVE_AVX2`, plus
     `-msse4.1` on the `*_sse41.c` files and `-mavx2` on `*_avx2.c`.
     `-DWEBP_USE_THREAD` must never be set: that is what keeps
     `pthread_create` out of `init.elf`, and the existing check after the
     `posixtest.elf` rule will say if it ever comes back. The two `_neon`
     and x86 files compile to nothing on the other processor.
   - `webp_decode.c` needs `-Iruntime/upstream/libwebp/src` for
     `webp/decode.h`.
   - `PICTURE_SRCS` (`test_picture_decode`): add `webp_decode.c` and the
     libwebp objects built for the host, because `picture_decode.c` now
     refers to `gfx_webp_decode_into`.
   - A host rule for `test_picture_formats` (maker plus test, the
     commands above), in `host-check`, and an `_x86` twin under Rosetta as
     `test_yuv_x86` has. Its subjects for `tools/suite_subjects.py`: the gfx
     kit's picture files.
3. **`runtime/upstream/stb/stb_impl.c`**: `#define STBI_ONLY_GIF` beside
   `STBI_ONLY_JPEG`. Its comment says "Only JPEG" and should say why GIF
   joined (above, *Why these decoders*).
4. **`user/bin/apps/photo.lua`**, line 6: `-- kosmos: opens png jpg jpeg gif
   webp`. Without it the two types show in Preferences with nothing that
   opens them.
5. **A guest check**: `x86-pictures` (`run_pictures.py`), or the display
   harness, opening a GIF and a WebP through `pictures.from` and holding
   the surface to the host's words. The host test proves the decoders; it
   does not prove the image links them.
6. **Roadmap**: item (9)'s GIF and WebP done when this lands. Animation and
   HEIC are open; HEIC's way is chosen (the first, FFmpeg's `hevc`, 30
   November 2026) and not built.
   Follow-ups, small: `settings.lua`'s wallpapers take `png jpg jpeg` only;
   `webpictures.lua` and `video.lua` sniff bytes by hand where
   `gfx.picture` now answers.

## Files

- `user/kits/gfx/picture_decode.h`: `GFX_PICTURE_MAX`, GIF and WebP, the
  dispatch by bytes.
- `user/kits/gfx/picture_decode.c`: GIF through stb, JPEG and GIF sharing
  one copy and reading the header first, the plain forms, and
  `gfx_picture_kind` and `gfx_picture_decode_into`.
- `user/kits/gfx/webp_decode.c`, new: WebP through libwebp, stills and an
  animation's first frame, under one lock.
- `user/kits/gfx/formats.c`, new: `gfx.gif`, `gfx.webp`, `gfx.picture`.
- `user/kits/gfx/gfx.c`: two lines, `kosmos_formats_open` declared and
  called beside `kosmos_jpeg_open`.
- `user/lib/pictures.lua`: GIF and WebP decoders and cover MIME types.
- `user/lib/filetypes.lua`: their names and their place among Pictures.
- `tools/test_picture_formats.c`, new: the host test.
