<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Screenshot

A picture of a region of the screen, of one window, or of the whole screen,
chosen with the pointer or a key, saved as a PNG and offered for what comes
next: copy it, mark it, add it to Backlog, find it in Tracker.

Diego, 10 December 2026: "also we need a take screenshot app that alllws me
to select a region of the screen, a window, the full screen,". It is on the
roadmap as WANTED the same day (`roadmap.md`, beside Kosmos Backlog).

The windows are drawn in `docs/screenshot.html`; what it stands on is drawn
in `docs/screenshot-architecture.png`, from
`docs/screenshot-architecture.html`. Designed on 10 December 2026, for
Diego to agree. Nothing here is built.

**What exists today.** `screenshot` (`user/bin/programs/screenshot.lua`)
takes the whole screen on Print Screen, Control Alt 1 and Super+Shift+3
(`wm.lua`'s `capture_key`, `wm/keys.lua`'s `capture` row), from quick
settings' Screenshot tile (`quick.lua`), and at a prompt. It borrows the
screen from the window manager (`wmproto.screen`, `watch`, `unwatch`),
encodes it with `gfx.encode_png`, writes
`/Home/Captures/screenshot-2026-12-10-175912.png`, and posts a "Screenshot
saved" banner whose press opens the picture (`testing.md` 18.365). There is
no way to take less than the whole screen.

---

## Part 1. What a person can do with it

1. **Take a region.** Super+Shift+4 freezes the screen and dims it. A drag
   draws a rectangle; the pointer is a crosshair, and the size in pixels
   sits under the rectangle as it grows. Let go and the rectangle stays,
   with eight handles to move its edges and corners and its middle to drag
   it whole. Return, a double click inside it or its Capture button takes
   it; Escape puts everything away. The arrows move the rectangle a pixel
   at a time, and with Shift they resize it, so a region can be chosen
   without the pointer. The last region is offered again next time.
2. **Take a window.** Space, while choosing a region, turns to choosing a
   window: the window under the pointer is lit with the accent and its
   size shown; a click takes it. Tab steps through the windows front to
   back for the keyboard. Its picture is the window alone, with its rounded
   corners clear, and with its shadow when the options say so.
3. **Take the whole screen.** Super+Shift+3, Print Screen and Control
   Alt 1, as today. Nothing to choose: the picture is taken at the key.
4. **The capture bar.** Super+Shift+5 (and Super+Shift+S, the Windows
   habit) opens a small bar under the strip: Region, Window and Screen,
   then Record Screen (the Screen Recorder, `screenrecord.md`), a timer,
   Options, and Capture. The bar is also the Screenshot application in the
   launcher pad and the Kosmos menu, and quick settings' Screenshot tile
   opens it.
5. **A timer.** None, 3, 5 or 10 seconds. The region or window is chosen
   first, on the live screen, and then a count shows over the screen and
   goes before the picture is taken, so a menu or a tip can be opened
   meanwhile.
6. **Options**, kept between uses: *Save to* Captures (the default),
   Desktop, Photos, Clipboard, or Other… (the Save window, `panel.lua`);
   *Show Pointer*, off by default; *Window Shadow*, off by default; *Show
   Thumbnail*, on by default.
7. **What happens after.** A thumbnail of the picture appears in the
   bottom right corner the moment it is taken, before the file is written,
   and stays six seconds, longer while the pointer is on it. On it: Copy,
   Mark Up, Add to Backlog, Show in Tracker, and Delete. A press on it
   opens the picture in Photo Viewer; a drag puts the file wherever it is
   dropped - a Mail message, a Tracker folder, a Write document. Without
   the thumbnail, the "Screenshot saved" banner says where the file is, as
   now.
8. **Copy.** The picture goes to the clipboard as a picture and as a file
   at once, so Write and Mail paste the picture and Tracker pastes the
   file.
9. **Mark Up.** Box, Arrow, Pen and Hide over the picture, in Photo Viewer,
   on Backlog's marking library (`annotate.lua`, `backlog.md` B6). Done
   writes the marked picture over the capture.
10. **Add to Backlog.** Opens Backlog's new item with the picture attached,
    as Backlog's own Super+B does with the whole screen (`backlog.md` 6).
11. **Named as now**: `screenshot-2026-12-10-175912.png`, the moment it was
    taken where you are, no spaces, so a prompt can name it.
12. **From a prompt or over Telnet**: `screenshot` (the whole screen, as
    now), `screenshot region`, `screenshot window`, `screenshot bar`, with
    `--timer 5`, `--pointer`, `--shadow`, `--clipboard` and `--backlog`.
    A region can be given in numbers, `screenshot region 100 80 640 400`,
    which is how a suite or the Mac takes one without a person.

**Not in the first version**: a region that scrolls a long window into one
tall picture, a free-hand shape, a picture of a menu on its own, and text
read out of the picture.

---

## Part 2. What it is made of

### 2.1 The pieces, and who builds each

The premise (`CLAUDE.md`, *Kits, servers and drivers supply; applications
orchestrate*) asks two questions of each piece: does another application
want it, and does something already supply it.

- **Choosing a region or a window is wanted three times**: by Screenshot,
  by the Screen Recorder (`screenrecord.md` lists "one window rather than
  the screen" as not in its first version), and by anything later that
  shares a part of the screen. So the chooser is one piece, in the window
  manager, with one door, `wmproto.choose`. **Screenshot builds it (S2)**;
  the Screen Recorder uses it when it records a region or a window.
- **Marking a picture already has a design**: `annotate.lua`, Backlog's
  B6. Screenshot's Mark Up uses it in Photo Viewer and adds no second
  copy. **Backlog builds it**; Screenshot's S6 comes after B6.
- **The banner's Add to Backlog** is Backlog's B5. The thumbnail carries
  the same button (`backlog new <path>`), and the banner keeps it for
  whoever turns the thumbnail off. **Backlog builds `backlog new`**;
  Screenshot calls it.
- **Super+B stays Backlog's**, the whole screen at once, as agreed
  (`backlog.md` decision 5). A region for Backlog is Super+Shift+4 and
  then the thumbnail's Add to Backlog.
- **Taking the picture exists**: the window manager lends the screen
  (`watch`), and `screenshot` already encodes and saves it. It grows; no
  second program takes pictures.
- **The rest exists**: the clipboard carries pictures and files
  (`wmproto.copy_kinds`, `clipboard.md` C1), the window's drag of files
  (`handlers.drag`, kind `files`), Photo Viewer, Tracker, the Trash
  (`files.to_trash`), the Save window (`panel.lua`), settings in a file
  (`settings.lua`), the banner (`notify.lua`), the stamp (`clock.stamp`).

### 2.2 Every piece, and what supplies it

| Piece | Supplied by | New? |
|---|---|---|
| The screen, copied into the caller's region | **the window manager's `watch`** (`wm.lua`, `remote.handlers.watch`), as `vncd` and `record-screen` use it | grows: `arrow` says whether the pointer is in the copy (decision 6) |
| Choosing a region or a window | **`wm/choose.lua`**, a part of the window manager in a file of its own, as `wm/switcher.lua` is; asked by `choose` on `/Running/wm/remote` | **new**, Lua |
| Its door for a program | **`wmproto.choose(screen, modes)`** in `wmproto.lua`, beside `screen` and `watch` | **new**, a few lines |
| The frozen screen, dimmed, the rectangle, handles, size, the lit window | drawn by `wm/choose.lua` into a picture the screen's size, put in the scene's top layer where the switcher's panel goes (`scene:above`), under the pointer | new picture; no new scene code |
| The crosshair | a second pointer picture beside the arrow (`wm.lua`, `CURSOR`), handed to the display with `hal_cursor_set` where it has one | **new**, a small table |
| Which window is where | `frame_of` and the window list, as `window_at` reads them | exists |
| Raising a covered window before its picture | the window manager's `raise` | exists |
| Cropping | `surface:view(x, y, w, h)`, no copy | exists |
| Rounded corners made clear | **gfx `cut_round(r)`**: the four corners outside a radius set to transparent | **new**, C, small |
| A window's shadow on a clear ground | gfx `shadow`, as the scene draws windows' | exists |
| PNG with transparency | **`gfx.encode_png(s, { alpha = true })`**: four channels to stb_image_write in place of three | grows, C |
| Encoding and writing | `gfx.encode_png`, then `fs.write` | exists (S1 measures it) |
| The program that does it all | **`screenshot`** | grows: modes, timer, options, thumbnail |
| The capture bar | **Screenshot, `user/bin/apps/capture.lua`**, a popup window drawn by the kit, as quick settings is | **new**, Lua |
| The thumbnail | a small popup window of `screenshot`, its picture `gfx.stretch`ed from the surface it already holds | **new**, in `screenshot` |
| Its menu of options and the timer's choices | the window manager's menus (`win:open_menu`, `hig.md` 5) | exist |
| Options kept | **`settings.lua`**, `/Home/Preferences/screenshot` | one entry |
| Copy | **`wmproto.copy_kinds{ picture = s, files = { path } }`** | exists |
| Drag the file out | the window's drag, kind `files` (`handlers.drag`) | exists |
| Mark Up | **Photo Viewer** on **`annotate.lua`** (Backlog B6) | B6 builds the library; Photo Viewer gains Mark Up |
| Add to Backlog | `backlog new <path>` (Backlog B5) | Backlog's |
| Show in Tracker, Delete | `filetypes.lua`'s open with a selection; `files.to_trash` | exist |
| The banner when the thumbnail is off | **`notify.lua`**, as now, with Backlog's Add to Backlog | exists |
| The keys | **`wm/keys.lua`**'s desktop keys: Super+Shift+4, Super+Shift+5, Super+Shift+S beside Super+Shift+3 | three rows |
| Record Screen in the bar | **`record-screen`** (`screenrecord.md` R3, built) | exists |
| The icon | Kosmos's own set, drawn as `tools/appicons.py` draws them | **new**: `screenshot.png`, 16, 32, 64 |
| Lucide icons on its buttons | `square-dashed`, `app-window`, `monitor`, `circle-dot`, `timer`, `copy`, `pen-line`, `list-todo`, `folder-open`, `trash`, `mouse-pointer-2` | art exists; names added to `tools/lineicons.py` |

**New, in all**: one part of the window manager in Lua, one application
(the bar), the program grown, two small things in gfx (C), three keys, an
icon, a settings entry. No server, no protocol header, no kit. Nebula is
untouched.

### 2.3 The chooser, in the window manager

**Why the window manager.** Choosing needs four things only the window
manager has: every pixel on the screen, every window's place and order,
the pointer before any window sees it, and the keys before any window sees
them. A full-screen window of an application would have to ask for all four
and would be in the picture itself. The switcher is the same shape - a
picture over everything, keys and presses taken while it shows - and
`wm/choose.lua` is built the way `wm/switcher.lua` is.

**The request.** `choose` on `/Running/wm/remote`, the door the window
manager mounts only in a program it starts whose header says `kosmos:
needs desktop` - so the same programs that may copy the screen may ask
which part of it a person means. The request carries the modes offered
(`region window screen`), the mode to start in, the last region, whether
the screen is frozen, and, when it is, the capability to the caller's
copy. The window manager **holds the reply** until a person has chosen or
put it away, and goes on drawing and answering others meanwhile (`CLAUDE.md`,
*Nothing waits on hardware*). The reply is one of:

```
{ ok = true, mode = "region", x, y, w, h }
{ ok = true, mode = "window", x, y, w, h, corner, window = <handle> }
{ ok = true, mode = "screen" }
{ ok = false, error = "put away" }
```

**Frozen** (decision 1): the caller watches, gets the frame, lets the copy
go (`unwatch`), and hands it to `choose`. The window manager maps it as
`watch` maps a copy and draws it as the ground of its picture, so the
person chooses from exactly the pixels that will be saved, and a menu or a
tip open at the key is still there. The window list is read at the same
moment, so a window that moves meanwhile is chosen where it was.

**Its picture** is the screen's size, in a region (`gfx.surface{ shared =
true }`): the frozen frame, darkened outside the rectangle by the look's
`overlay` at about 45%, the rectangle's one-pixel accent frame, its eight
handles, the size under it in the overlay's face, and the Capture button
beside the size. A move redraws only the old and new rectangles' edges,
so a drag costs two thin strips of blits a pass. At 1920 by 1080 the
picture is 8 MB, held while choosing and freed after; at 3840 by 2160, 33
MB. The switcher's panel has only ever been a few hundred pixels across,
so S2 checks first that the scene's top layer takes a picture the screen's
size at the cost of one blit; if it does not, the scene grows a darkening
with a clear rectangle, in C, and the picture shrinks to the frame and its
handles.

**Its keys and presses** are taken in `capture_key`'s chain, after the
lock and with the switcher's: Escape, Return, Space, Tab, the arrows and
Shift. While the chooser shows, nothing reaches a window, and the lock and
Super+L still work.

**The pointer is the crosshair** while choosing a region, and the arrow
while choosing a window.

### 2.4 A window's picture

**Cropped from the frozen screen, at the window's frame** (`frame_of`).
When something covers part of it - another window, a menu, the dock - the
window manager raises it, the copy is taken again after one composed
pass, and the crop comes from that (decision 4). The window's corners,
outside the look's radius, are made clear (`cut_round`); with *Window
Shadow* on, the picture is grown by the shadow's reach (`gfx.shadow_reach`)
and the shadow drawn on the clear ground under it. Either way the PNG has
an alpha channel (`encode_png{ alpha = true }`), so the picture sits on a
document or a web page without four specks of wallpaper.

### 2.5 The pointer in the picture

Whether the arrow is in a copy of the screen depends today on the display:
where the display draws the pointer itself (virtio-gpu's cursor, `hal_cursor_set`)
it is in no frame; where the compositor draws it, it is in every copy
(`wm.lua`, *The pointer drawn by the display*). So `watch` grows a word,
`arrow`, and the window manager makes the copy with the arrow drawn in or
left out as asked, whichever way the display works. *Show Pointer* off is
`arrow = false`.

### 2.6 What crosses where

- **No stream.** A picture is taken once. The only recurring thing is the
  pointer while choosing, which is the window manager's own input.
- **The screen** is a region the caller made and lent (`watch`), as now.
  The chooser maps the same region as the ground of its picture; the
  picture it draws over it is its own, and freed when the choice is made.
- **The choice** is a message: a mode, four numbers, a radius, a handle.
- **The picture to the disk**: `gfx.encode_png` returns the PNG as a Lua
  string, one to four megabytes, written with `fs.write`. Once per
  picture, so it is allowed; if S1 measures the string itself as a cost
  at 4K, the encoder writes into a region and the file is written with
  `fs.write_from`.
- **The thumbnail** is the surface the program already holds, scaled down
  in C. Nothing is decoded.
- **To the clipboard**: one region holding the picture and the path
  (`copy_kinds`).

### 2.7 C or Lua

The chooser, the bar, the program and the thumbnail are Lua: they decide
what is drawn and where, and nothing in them is a loop over pixels. Every
pixel is touched in C: the copy (`blit`), the darkening (`wash`), the
crop (`view`), the corners (`cut_round`, new), the shadow, the scaling
(`stretch`), the encoding. The window manager's Lua grows by one file;
`frames` will say whether a drag of the rectangle costs anything that
shows (S2).

### 2.8 The busiest path: a key to a saved PNG

Super+Shift+4, a rectangle dragged, and let go. At 1920 by 1080:

| Stage | Who | Expected |
|---|---|---|
| The key, `launch{ program = "screenshot", args = "region" }` | window manager | nothing a person feels |
| The program started and its libraries read | init, `/Kosmos` | to be measured in S1; the largest fixed cost before the screen dims |
| `watch`: the whole frame copied into the program's region | window manager, `blit` | about 1.5 ms at 1720 by 1440 (`screenrecord.md`) |
| `unwatch`, `choose`: the frozen picture made and composed once | window manager, `blit`, `wash`, the window server | a full-screen composition, a few ms |
| **The person chooses** | - | seconds |
| Crop | `view` | nothing |
| The thumbnail shown | `stretch` to 240 wide, a popup window opened | a few ms; this is the moment the person sees it was taken |
| **Encode** | `encode_png`: a loop to RGB, then stb_image_write's deflate | **the cost**, to be measured in S1; stb's deflate is simple and slow |
| Write | `fs.write` to `/Home`, `diskfs` | one to four megabytes, one request |

The person sees the picture taken when the thumbnail appears, which is
before the encoding, so the encoding is off the path they feel. It still
decides how soon Copy, Add to Backlog and a second capture work. S1
measures it on the M700 at its 1720 by 1440 and on the T14; if it is over
150 ms, `encode_png` moves to the Compress Kit's deflater (`tdefl`, as
`compress.deflate_into` uses it) at a fast level with PNG's row filters,
held to the old output's pixels by a host test.

**Measured under QEMU (TCG, x86-64) in S1, 10 December**, a whole
1920 by 1080 screen by `screenshot` with no choosing, four runs: started
17 to 46 ms, copied 8 to 29 ms, encoded 393 to 462 ms, written 5 to 10 ms.
The encode is nine tenths of it. TCG is several times slower than the
M700's cores, so this says where the time goes rather than how long it
is there; the M700's figure decides whether the encoder moves.

---

## Part 3. The windows

Drawn in `docs/screenshot.html`, to the Human Interface Guidelines:

- **The capture bar** (a popup, `hig.md` 9: it takes the keys): 46 high,
  under the strip, centred. Region, Window, Screen as segments with their
  icons; a rule; Record Screen; a rule; Timer and Options as dropdowns;
  Capture, the go button; and ×. Escape closes it. Capture with Record
  Screen chosen reads Record.
- **The region overlay**: the frozen screen, dimmed; the rectangle with
  eight handles; under it "1280 × 720" and Capture. No words explaining
  the keys (`hig.md` 11, rule 3); Shortcuts lists them.
- **Window picking**: the window under the pointer lit with the accent at
  20% and its frame in the accent, its size beside its title.
- **The timer**: a large count in the middle of the screen, drawn by the
  chooser and gone before the copy.
- **The thumbnail**: 240 wide, rounded and shadowed as a banner is, bottom
  right above the dock; the buttons show while the pointer is on it.
- **The banner**, as now, when the thumbnail is off.

---

## Part 4. Decisions for Diego

**Agreed, 10 December 2026: every recommendation below** (Diego: "agree
all screenshot recommendations, build it"). S1 to S5 are being built in
order, S6 after Backlog's B6.

1. **Frozen or live while choosing.** Frozen: the screen stops at the key
   and the person chooses from the pixels that will be saved, as Windows'
   Snipping Tool does; menus and tips stay open. Live: the screen goes on
   moving under the rectangle, as macOS does. *Recommended: frozen*, and
   live only with a timer, whose point is to change the screen before the
   picture.

2. **The keys.** Super+Shift+3 the screen (as now, with Print Screen and
   Control Alt 1); Super+Shift+4 a region, Space for a window; Super+Shift+5
   the bar, as macOS has them; and Super+Shift+S the bar too, as Windows'
   Win+Shift+S opens its bar. None is taken (`wm/keys.lua`: Super+Shift+3
   is the only Super+Shift chord with a digit; Super+B is Backlog's).
   *Recommended: all four.* Super chords are read as the character the
   layout makes: Shift+3, 4 and 5 make #, $ and % on US and Latin American
   keyboards alike, and on a Spain keyboard Shift+3 makes ·, which is the
   keyboard question `keys.md` decision 3 still has open.

3. **One bar for pictures and films.** The Screen Recorder's agreed design
   has Super+Shift+5 start and stop a recording (R4) and a window of its
   own (R5); neither is built. macOS puts both in one bar. *Recommended:
   one bar.* Super+Shift+5 opens it; Record Screen in it starts
   `record-screen`; while recording, Super+Shift+5 stops it, as R4 says.
   R5's size and rate go into Options when Record Screen is chosen, and
   the films are in Tracker's Captures. The Screen Recorder needs no window
   of its own.

4. **A window's picture when something covers it.** (a) The window's frame
   cut from the screen as it was, whatever is over it; (b) the window
   raised and its frame taken again when something covers it; (c) the
   window's own pixels, copied by the window manager from its surface, its
   header band and any inset, whatever covers it. *Recommended: (b).* It
   uses only `raise` and `watch`; (c) is a second way of composing a window
   that has to agree with the window server's.

5. **Corners and shadow.** *Recommended: the corners clear, the shadow off
   by default with Window Shadow in Options.* A shadow adds a margin most
   people then cut off; clear corners cost nothing to keep.

6. **The pointer.** *Recommended: left out, with Show Pointer in Options.*
   Today it depends on the display (2.5), which is the one choice nobody
   made.

7. **After a capture: a thumbnail or the banner.** The thumbnail is the
   picture itself in the corner, at once, with five buttons and a drag; the
   banner says it was saved and takes two buttons at most (`notify.lua`).
   *Recommended: the thumbnail*, with the banner when Show Thumbnail is off.
   The thumbnail is the result of a person's own key, so Do Not Disturb
   does not hold it.

8. **Where a picture goes.** Captures, with Clipboard as one of Save to's
   choices (macOS), or the clipboard always (Windows). *Recommended:
   Captures, and Copy on the thumbnail*; Save to Clipboard for whoever
   wants no file.

9. **Mark Up.** In Photo Viewer on `annotate.lua`, writing over the capture
   on Done; or a small Mark Up window of Screenshot's own. *Recommended:
   Photo Viewer*: the picture's viewer is where a picture is changed, and
   Mail and Backlog get the same marks from the same library.

10. **Super+B.** Backlog's key stays the whole screen at once, as agreed;
    or it opens the region chooser first. *Recommended: as agreed.* A
    region for Backlog is Super+Shift+4 and Add to Backlog.

11. **When, and Release 1.** `release1.md` Phase 0 starts no new designs
    but Wi-Fi's; this one Diego asked for himself, as he did Backlog.
    *Recommended: S1 to S5 after Backlog's B5*, which changes `screenshot`
    and its banner first, *and S6 after B6*. It replaces what Print Screen
    does today, so it is in the image for Release 1.

---

## Part 5. Steps

Each step ends in a permanent test with a control that has to fail when
the piece is broken, so a pass is known to bite. A new suite,
`x86-screenshot-app` (`tools/run_screenshot_app.py`), names its subjects in
`tools/suite_subjects.py` - `program:screenshot`, `app:capture`, the
window manager's `choose.lua`, `kit:gfx` - and fits the gate's budget;
`run_screenshot.py`, `run_quick.py` and `run_record_screen.py` keep holding
what they hold now. Every picture is read back on the Mac with `tools/kfs.lua
get` from the stopped machine's disk, as Cafesa3D's render is.

- **S1 - the copy with or without the arrow, and the path measured.**
  `watch{ arrow = }`; `screenshot` prints the time of each stage of 2.8;
  the encode timed at 1920 by 1080 in QEMU and on the M700, and written
  into 2.8. *Checked*: with the pointer parked over a known patch, the
  saved picture's pixels there equal a screendump taken with the pointer
  away; with `--pointer`, they differ by the arrow's shape. *Control*: the
  same with the window manager told to ignore `arrow` (a test word) - the
  first check must fail, on the build where the compositor draws the arrow.

- **S2 - the chooser.** `wm/choose.lua`, `choose`, `wmproto.choose`;
  `screenshot region` and `screenshot window` with the frozen screen,
  handles, the size, the keys, and the crosshair. *Checked*: a region
  dragged from 300,200 to 940,560 saves a 640 by 360 picture whose pixels
  equal the same crop of a screendump taken before the key; `screenshot
  region 100 80 640 400` saves that rectangle; a window clicked saves its
  frame's size; the arrows move a chosen region by one pixel. *Controls*:
  no pixel of the darkening or the frame is in the picture (the crop is
  compared, so one stray row fails it); Escape saves nothing and the
  folder's count is unchanged; a program started without `needs desktop`
  asking `choose` is refused; `frames` while dragging shows no collecting
  pass over 2 ms more than with the chooser away.
  **Built 10 December, but the crosshair and `frames`** (0.12.343):
  `wm/choose.lua` shows the caller's frozen copy as the scene's whole
  ground, as the lock shows its picture, so the scene needed nothing new;
  a change draws again only the old and new rectangles with their handles
  and size. The remote door holds the reply (`remote.HELD`). `screenshot
  region`, `region X Y W H` and `window`. In QEMU, a drag from 300,200 to
  940,560 gives 640 by 360 (the far corner is not in it), one pixel off
  where the tablet's scaling lands. The picture equals the chooser's
  screen inside the rectangle at every pixel but the handles' squares,
  and the same comparison widened by two pixels sees the frame and the
  darkening at about 35,000; the first comparison, with a screendump
  before the key, failed on the Log window scrolling meanwhile. A program
  without `needs desktop` cannot ask: the door is not in its namespace at
  all, which S1's suite already holds. **The crosshair, Capture and the
  last region** (0.12.344): the crosshair is handed to a display that
  draws the pointer, and otherwise drawn by the scene in place of the
  arrow, round its hot spot; a check finds its dark arm at the pointer,
  and fails with the arrow drawn instead (the control). Capture beside
  the size takes the region; the next `screenshot region` offers the one
  taken last. `frames` while dragging is still to be measured.

- **S3 - a window's picture.** Raised when covered, `cut_round`,
  `encode_png{ alpha = true }`, Window Shadow. Host test
  `tools/test_cutround.c` for the corners against a scalar reference.
  *Checked*: a window half under another is saved whole, with no pixel of
  the other's colour in it; the corner pixel's alpha is 0 and the middle's
  255; with the shadow, the picture is larger by `shadow_reach` each way.
  *Control*: the same window saved with raising turned off by a test word
  contains the covering window's colour - so the check can see it.
  **Built 10 December, but Window Shadow** (0.12.345): a window taken is
  raised when another overlaps it, the reply says so, and `screenshot`
  copies the screen again after a pass; `cut_round` (`draw.c`) sets each
  pixel's alpha to `fill_round`'s coverage, clear outside the look's
  corner and opaque inside, the colours kept, and `encode_png{ alpha =
  true }` writes it. `cut_round` is one loop that touches each pixel once;
  `test_draw` holds it to `fill_round` within a unit rather than to a
  vector version of itself, since there is none. The control is the
  suite's own, in place of a test word: the picture compared with the
  screen before the key, when the window was covered, differs at 1,769
  points. Window Shadow waits for Options (S4), where it is chosen.

- **S4 - the bar and the keys.** `capture.lua`, Super+Shift+4, 5 and S in
  `wm/keys.lua` and Shortcuts, the timer, Options kept in
  `/Home/Preferences/screenshot`, Save to, Record Screen starting
  `record-screen`; quick settings' tile opens the bar. Built to
  `screenshot.html` and put beside it. *Checked*: each key opens what it
  says; with the timer at 3 the picture's moment is at least 3 s after
  Capture by the counter; a choice in Options survives a restart of the
  desktop. *Controls*: the bar is in no picture it takes (compared with a
  screendump before it opened); the count is in no picture; Record Screen
  and then Super+Shift+5 leaves a film `run_record_screen.py`'s reader
  accepts.
  **Built 10 December** (0.12.346): `capture.lua`, a popup under the strip
  with the drawing's segments, rules, Timer, Options, Capture and ×;
  Super+Shift+4 is `screenshot region`, Super+Shift+5 and Super+Shift+S
  open the bar, and stop a recording while there is one. Options holds
  Save to (Captures, Desktop, Photos, Clipboard) and Show Pointer; Window
  Shadow and Show Thumbnail wait for S5. The timer's count is a window of
  `screenshot`'s own, closed before the copy, and every copy now waits for
  a pass composed after it was asked for (`watch` starts unclean), so a
  window closed just before is gone from it. Quick settings' tile opens the
  bar. The dropdown drew no line icon at all - it asked for a 16-pixel
  picture and they come at 15 - which Backlog's About had shown blank too.
  The choice surviving is checked across two openings of the bar, which
  read the file again; a restart of the desktop is not part of the suite.

- **S5 - after the picture.** The thumbnail: Copy, Add to Backlog, Show in
  Tracker, Delete, a press, a drag; the banner when it is off.
  *Checked*: Copy then paste in Write gives a picture of the same size,
  and in Tracker a file; Delete puts the file in the Trash; a drag onto a
  Tracker window copies the file there. *Controls*: a second capture
  while a thumbnail shows has no thumbnail in it; with Show Thumbnail off
  the banner appears and no thumbnail window opens.
  **Built 10 December, but three pieces** (0.12.347): `screenthumb.lua`, a
  banner window bottom right, so it takes presses and never the keys; the
  picture `stretch`ed into 248 by 140 from the surface `screenshot` holds,
  after the file is written (encoding is most of the time, and it comes
  before either). Its buttons show while the pointer is on it: the window
  manager now sends a banner that asks (`track`) the pointer over it and a
  leave, as it sends the focused window. Copy holds the picture and the
  path in one copy; Add to Backlog runs `backlog new`; Show in Tracker opens
  the folder, since Tracker cannot yet select a file it opens on; Move to
  Trash uses `files.to_trash`; a press opens the file with its opener; a
  drag carries the path, and Tracker, as with any drop, moves it into the
  folder it shows. The next capture writes `close` to it first and waits
  for a pass without it. With Show Thumbnail off (Options), the banner
  says where the file is and offers Add to Backlog. Not built: the
  buttons' tips, which the kit's icon buttons do not have; the picture's
  own corners rounded inside its frame; Window Shadow, which
  needs the shadow written as alpha on a clear ground - `gfx_shadow` only
  darkens what is under it - and is a step of its own. The suite checks
  Copy by the clipboard's kinds and sizes, which Write and Tracker read,
  rather than by pasting into Write.

- **S6 - Mark Up**, after Backlog's B6. Photo Viewer's Mark Up on
  `annotate.lua`; Done writes over the capture. *Checked*: a box drawn and
  Done changes the file and the thumbnail. *Control*: Cancel leaves the
  file byte for byte as it was.
  *Built in 0.12.349*: the thumbnail's Mark Up (the pen, after Copy)
  starts `photo --markup <file>`, and the thumbnail goes, as its other
  buttons do. Photo Viewer has Mark Up in its header and its menu, for
  PNG files, since Done writes a PNG; the sheet is `annotate.sheet`, and
  Done writes over the file and shows it again. The kit gained
  `ui.forget_picture(path)`, which drops a file's decoded picture and its
  thumbnails, so a file changed on disk is read again. What is checked
  changed with the thumbnail going: Photo shows the file again after
  Done, in place of the thumbnail. `testing.md` 18.1248.

### After

- The Screen Recorder records a region or a window, through the same
  `choose` (the Record Kit converts only the chosen rectangle).
- A scrolling capture of a long window.
- Text read out of a picture, if a kit for it ever exists.
