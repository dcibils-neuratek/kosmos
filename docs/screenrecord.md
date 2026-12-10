<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Screen Recorder

What is on the screen, recorded to an MP4 in `/Home/Captures`. Asked for on
27 September 2026 ("screen recording app that stores videos as mp4",
`roadmap.md` 6x) and chosen on 1 December 2026 as the way to film Kosmos on
the M700 for the website: of the four ways offered (Diego filming the
monitor, frames over VNC, the recorder, QEMU) Diego chose "Build the screen
recorder".

The window is drawn in `docs/screenrecord.html`; what it stands on is drawn
in `docs/screenrecord-architecture.png`, from
`docs/screenrecord-architecture.html`.

## What a person can do with it

1. **Record the whole screen** to `/Home/Captures/screen-2026-12-01-163012.mp4`,
   named like a screenshot, beside the screenshots and the camera's films.
2. **Start it three ways**: the Record button in its window; **Super Shift 5**
   anywhere (the screenshot is Super Shift 3); and `record-screen` at a prompt
   or over Telnet, which is how a recording is made from this Mac.
3. **Count in.** Three, two, one in the window, so the window itself can be
   hidden before the first frame. From a key or a prompt it starts at once.
4. **See that it is recording**: a red dot and the time in the Deskbar's
   indicators while it runs, and nothing else on the screen, so the film
   shows the desktop and not the recorder.
5. **Stop it** with the dot, with Super Shift 5 again, or with
   `record-screen stop`. A notification says where the film is, with
   Open (the Video Player) and Show in Tracker.
6. **Choose the size**: the screen's own, or half of it, which an encoder
   keeps up with on a slower machine. And the rate: 30 or 60 frames a second
   at most.
7. **A recording plays at the speed it happened.** Each frame is timed by
   the counter as it is taken, as the camera's are, so a machine that cannot
   encode every frame makes a film with fewer of them, never a slow one.
8. **It stops by itself** when its memory is full, and says so, keeping what
   it has.

Not in the first version, and said so in the window: one window rather than
the screen, sound, and a pointer drawn by the display rather than the
compositor (on QEMU's virtio-gpu the arrow is the display's, and a film
there shows no pointer; on the PCs the compositor draws it and it is in the
film).

## What it is made of

The premise (`CLAUDE.md`, *Kits, servers and drivers supply*): the recorder
is the thinnest layer there is. Everything it needs already exists, but two
doors that have to take a second user.

| Piece | Supplied by | New? |
| --- | --- | --- |
| The screen, as composed | The window manager's `watch` and `watched` (`/Running/wm/remote`), which `vncd` and `screenshot` already use | **Changed**: lent to several at once |
| Pixels into the encoder's planes | The Record Kit | **New**: BGRA in, scaled by a half when asked, in SIMD |
| H.264 in an MP4 | The Record Kit (`minih264e` and `minimp4`, as the camera records) | no |
| The file | `/Home`, one `write_from` of a region | no |
| The dot in the Deskbar | `indicators.lua`, as the battery and the volume | **New**: an indicator |
| The key | The window manager's capture keys, beside the screenshot's | **New**: a binding |
| The notification | `notifications.lua` | no |
| The window | The UI kit | **New**: a small application |

### The screen lent to more than one

Today `watch` keeps one watcher. A second `watch` lets the first go ("another
asked"), so a screenshot taken while a VNC viewer is connected takes the copy
from `vncd`, which watches again and gets the whole screen copied. Seen on the
M700 on 8 October. A recorder would make that worse, since it holds the copy
for minutes and `vncd` would take it back every second.

So `watcher` becomes a list, each with its region, its surface and its own
rectangles since it last asked. After a rectangle is composed it is copied
into each. With nobody watching, nothing is copied, as now. The cost on the
frame path is a blit of what changed for each watcher, which `vncd` already
pays for one.

### The recorder

**Two processes, so the encoder is not in the display band.** Every program
that opens a window is promoted to the display band (`process_grant_screen`,
the known wrong recorded in `init.lua`). An encoder busy on a whole core in
that band would compete with the compositor it is filming. So:

- **`record-screen`**, a program with no window, does the recording. It runs
  at the normal priority, below the desktop and every application, and is
  what the key, the window and a prompt start or stop.
- **Screen Recorder**, the application, is a window that starts and stops it,
  shows the size and rate, and lists the films recorded.

`record-screen` borrows the screen with `wmproto.watch`, as `vncd` does, into
a region of its own. Its loop, timed by the counter:

1. Ask `watched` for the rectangles changed since the last frame. None, and
   the frame is the one before, so nothing is encoded and the time goes on.
2. Convert those rectangles of the copy into the I420 planes it keeps. Only
   what changed; the rest of the planes are the frame before.
3. Encode the planes (`recorder_frame`), timed at the moment of step 1.
4. Sleep until the next frame is due, never for nothing (`CLAUDE.md`,
   *Nothing waits on hardware*).

The file is put together in a region sized from the free memory, at most a
gigabyte, and written in one `write_from` when the recording stops, as the
camera's is. A minute at 1720 by 1440 is about 30 to 60 MB.

**Tearing.** The window manager composes while `record-screen` converts, so a
rectangle can be half of one frame and half of the next. The conversion of
the changed rectangles takes a few milliseconds and composes are 16 ms apart,
so it will be rare; if a film shows it, the copy can be double-buffered,
which is the window manager's existing `flip` shape.

### Byte work in C, decisions in Lua

`record-screen` and the window are Lua. The conversion is C in the Record
Kit: `recorder_bgra(r, at, pitch, rects, half, time_us)` takes the region's
pixels and the changed rectangles, writes them into the planes, and encodes.
Vector types for the conversion, as `pack.c` is written, held to the scalar
loop by `tools/test_record.c` on the Mac. The camera keeps `recorder_yuy2`.

### The busiest path, and where the time goes

A frame of a busy desktop at the M700's 1720 by 1440:

| Stage | Who | Expected |
| --- | --- | --- |
| Copy changed rectangles into the watcher's region | window manager | already paid for `vncd`; a full screen is about 1.5 ms |
| Convert changed rectangles to I420 | Record Kit, C, SIMD | about 2 ms for the whole screen |
| Encode | `minih264e`, SSE2 | **the cost**: to be measured, R1 |
| Write | `minimp4` into the region | small |

The encoder is the unknown. `minih264e` is one thread. If it cannot keep 30
frames a second at the full size on one M700 core, the film has fewer frames
(it still plays at the right speed) or is recorded at half size, and the
measurement says which. A second encoder thread is the step after, not the
first.

## Steps

- **R1** - the Record Kit takes BGRA: `recorder_bgra`, scalar and SIMD, held
  together by `tools/test_record.c`, and the encoder timed there and on the
  M700 at both sizes.
- **R2** - the screen lent to several: `watch` keeps a list; `vncd`,
  `screenshot` and a recorder at once. A suite: a screenshot taken while
  `vncd` watches leaves `vncd` watching.
- **R3** - `record-screen`: start, stop, the file in `/Home/Captures`; a
  suite records five seconds of a moving window in QEMU and reads the film
  back with the Media Kit (its frames, its length, its first picture).
- **R4** - the key and the dot: Super Shift 5, the indicator, the
  notification.
- **R5** - the window: Record with its count, size, rate, the films.
  **Changed 10 December 2026**: Screenshot's capture bar has the Record
  button, the size and the rate, and Super+Shift+5 opens the bar (it
  still stops a recording), so R5's own window is not built
  (`screenshot.md` decision 3, agreed).
- **R6** - the website's film, recorded on the M700.
