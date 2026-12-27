<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Photo Viewer, reworked: browse, look, and quick edits

Diego, 6 December 2026: "we need to rework and recreate photo viewer with
the new UX guidelines, added features like rotation, coloring, sharpness,
color histogram, etc".

This document has the feature set, what other viewers do, the
architecture, the busiest path, the decisions and the steps.
`photos.html` is the window in five states, and `photos-architecture.png`
is what it stands on, drawn from `photos-architecture.html`. It was
written on 6 December 2026, before any of it is built, for Diego to
agree.

**The one question that shapes the rest** is how a viewer that edits
stays out of Kosmos Paint's way. Paint was agreed on 22 November
(`photoedit.md`), and its Simple view, P4, already develops a photograph
with crop, straighten, rotate and flip, light and colour sliders, Looks,
sharpen, noise, vignette and a histogram. Writing those again inside the
viewer would be the second copy the premise forbids (`CLAUDE.md`, *Kits,
servers and drivers supply; applications orchestrate*). So the answer
here is: **the viewer's edit is Paint's Develop layer**, the same
parameters on the same kits. The viewer offers the part of it a person
wants while looking through a folder. Everything past that is *Edit in
Paint*, which opens the photograph with the edit still live.

---

## In short

- **A Document window to the HIG** (`hig.md` 2.1): one header row with
  previous and next, the picture's name and its place in the folder, the
  tools, and ⋮ last. The picture fills the rest. A filmstrip of the
  folder runs along the bottom and can be hidden.
- **Browse a folder**: next and previous by key, wheel or filmstrip; fit,
  zoom and pan; full screen; a slideshow; the picture's facts from its
  EXIF; Move to Trash, Open With, Set as Wallpaper, Copy.
- **Quick edits**: rotate and flip; crop and straighten; light (exposure,
  contrast, highlights, shadows, whites, blacks); colour (temperature,
  tint, vibrance, saturation, and a Look); detail (sharpness, noise);
  vignette; Auto. A live colour histogram over the sliders. Before and
  after, undo, and Revert to Original.
- **Nothing is overwritten by default** (decision 2). *Save Copy* writes
  the edited picture beside the original. The copy carries the edit and
  the original's name as attributes, so it reopens with its sliders where
  they were. *Replace Original* is in ⋮, and the original goes to the
  Trash.
- **Rotation alone is lossless** (decision 3): a JPEG turned in the
  viewer has only its orientation tag rewritten.
- **The application is thin.** Every piece below it is a kit Paint
  already planned, most of them being built now in Paint's lane:
  - the Graphics Kit's `grade.c`, `effects.c`, `scopes.c` and
    `resample.c` (P0);
  - `undo.lua`, `params.lua` and `exportsheet.lua` (P0);
  - the Canvas Kit, for the preview pyramid and the view's ring (P1);
  - the Picture Kit, for reading, writing, EXIF and colour profiles
    (P2).
- **New pieces are small, and each is shared**: `develop.lua`, the
  Develop recipe declared once for both applications; `exif.c` in the
  Graphics Kit, one EXIF reader for the system and the Picture Kit; and
  the Library kit taught pictures, so the date a photo was taken is an
  attribute Tracker and Search read too.
- **A slider drag repaints from a downscaled level of the picture.** A
  24-megapixel photograph is graded at the size it is seen, about 1.2
  megapixels in a 1400 by 900 window, *estimated* at 6 to 10 ms a frame
  on the M700. The full size is made only when it is saved or zoomed
  into.

---

## 1. What other viewers do

From what I know of each one's current version; I did not re-read their
documentation for this. A line each, then what they share.

- **macOS Preview.** Adjust Color is a panel with a histogram whose
  black and white points can be dragged, and sliders for exposure,
  contrast, highlights, shadows, saturation, temperature, tint, sepia and
  sharpness, with Auto Levels. Rotate, flip, and crop to a selection.
  Edits go into the file when it is saved, and Revert To steps back
  through saved versions. Export changes the format.
- **macOS Photos.** Edit has three tabs: Adjust, Filters, Crop. Adjust
  holds Light, Color, Black & White, White Balance, Curves, Levels,
  Definition, Selective Color, Noise Reduction, Sharpen and Vignette, each
  folding open. Edits never touch the file: they are kept in the library,
  and Revert to Original is always there.
- **Windows Photos.** A filmstrip along the bottom of the viewer. Edit
  has Crop (rotate, flip, aspect ratios, straighten), Adjustment
  (brightness, exposure, contrast, highlights, shadows, vignette,
  saturation, warmth, tint) and Filters. It ends with a choice: Save,
  which overwrites, or Save as copy.
- **GNOME Loupe (Image Viewer).** Viewing first: zoom and pan by
  gesture, rotation, a properties panel with the camera's facts and the
  place the photo was taken, Set as Background, Move to Trash. It opens
  instantly, and that is most of its point.
- **Shotwell.** A library. Its editor has rotate, crop, straighten, red
  eye, an Adjust dialog (exposure, contrast, saturation, tint,
  temperature, shadows, highlights) over a histogram, and Enhance. Edits
  are kept in its database and become pixels on export.
- **Haiku ShowImage.** BeOS's lineage: it browses the folder of the
  picture it opened, has a slideshow, full screen, zoom, rotate and flip,
  a selection to crop or copy, Save As in any format a translator writes
  (the Translation Kit, which is what the Picture Kit is here), and Set
  as Desktop Background.

**What they share**: one picture at a time with its folder beside it;
rotate, flip and crop in every one; a short list of light and colour
sliders, with a histogram in the better ones; and a clear answer to "what
happens to my file". That last one varies most. Preview overwrites with
versions behind it. Windows asks every time. Photos and Shotwell never
touch the file, because they own a library. Kosmos has no library
(`photoedit.md`, *Left out*: photographs are files in folders, found by
their attributes), so its answer has to work on plain files. Decision 2
is that answer.

**What none of them does in the viewer**: layers, masks, brushes,
selections, curves by hand, healing. Those are the editor's, here Paint.

---

## 2. What a person can do (the feature set)

### Looking

1. **Open** a picture from Tracker, the Open window, a drop, or the
   command line (`photo /Home/Photos/harbour.jpg`). PNG, JPEG, WebP and
   GIF today; AVIF, HEIF, TIFF and BMP when the Picture Kit reads them
   (`photoedit.md` P2, P12). A JPEG shows upright by its EXIF
   orientation, which today it does not.
2. **Browse its folder**: Right and Left, or the wheel over the
   filmstrip, step through the pictures in the folder. The header says
   where you are: "12 of 48". The order is by name, or by the date taken
   (decision 9). A picture added to the folder while it is open joins
   the filmstrip.
3. **The filmstrip**: thumbnails of the folder along the bottom, the
   current one marked. A click shows it. Hidden and shown from ⋮ (View,
   Filmstrip) and with F, and hidden in full screen.
4. **Zoom and pan**, as agreed on 7 October (`roadmap.md`, *Photo Viewer
   zooms*): Actual Size (Ctrl 0), Zoom to Fit (Ctrl 9), Zoom In (Ctrl +)
   and Zoom Out (Ctrl -), through fixed steps from 25% to 800%; Ctrl and
   the wheel zoom about the point under the pointer; a picture larger
   than the window is dragged, or moved by the wheel. A double-click
   toggles between Fit and 100%. The scale shows in the sub-line while
   it is not Fit.
5. **Full screen** (F11): the picture on black, nothing else. Moving the
   pointer brings up a bar at the bottom with previous, play, next, the
   count and Exit; it fades after two seconds still. Escape leaves.
6. **Slideshow**: the folder from the current picture, full screen, each
   picture for 3, 5 or 10 seconds with a short cross-fade. Space pauses,
   the arrows step, Escape ends.
7. **Info** (I, or the ⓘ tool): a panel on the right with the picture's
   facts, in cards (`hig.md` 7):
   - the file: name, kind, size on disk, dimensions, megapixels, folder;
   - the camera: make and model, lens;
   - the exposure: aperture, shutter, ISO, focal length, flash;
   - when it was taken;
   - its colour profile (sRGB, Display P3, Adobe RGB);
   - where it was taken, as coordinates, with *Show in Maps*.

### Doing things with it

8. **Move to Trash** (Delete): at once, with a banner offering Put Back
   (decision 10). The next picture shows.
9. **Open With**: every application that opens the kind, the default
   first, as Tracker's right click has it (`filemenu.lua`).
10. **Set as Wallpaper**: the picture as it is on disk, through the
    window manager's `wallpaper` message, as today.
11. **Copy** (Ctrl C): the picture, as shown with its edit, at full size,
    onto the clipboard as a picture (`wmproto.copy_kinds`).
12. **Edit in Paint** (Ctrl E): Kosmos Paint opens the photograph as a
    new document, with the edit as its live *Develop* layer (decision
    5). Shown only once Paint is built (`hig.md` principle 5).

### Quick edits

Editing is a mode. Pressing Adjust, Crop or a rotation puts the window
into it: the filmstrip steps aside, the panel opens on the right, and the
header's go button becomes **Save Copy** (or **Save**, below).

13. **Rotate and flip**: Rotate Left and Right by 90 (Ctrl [ and Ctrl ]),
    Flip Horizontal, Flip Vertical. In viewing mode, a rotation is
    written to the file at once and losslessly (decision 3).
14. **Crop and straighten**: a frame with handles over the picture and a
    rule-of-thirds grid while it moves; a ratio (Free, Original, Square,
    4:5, 3:2, 16:9, and the same turned); a straighten dial from -45 to
    45 degrees under the picture, the crop kept inside the turned
    picture; Reset.
15. **Adjust**, in folding sections, each with its own Reset:
    - **Light**: Exposure, Contrast, Highlights, Shadows, Whites,
      Blacks;
    - **Colour**: Temperature, Tint, Vibrance, Saturation;
    - **Look**: one of the eight Looks Paint and Cut share, as a row of
      small previews, with a Strength slider;
    - **Detail**: Sharpness, Noise reduction;
    - **Vignette**: amount.

    A slider shows its value; a double-click on it resets it.
16. **Auto**: one button that sets exposure, contrast, whites, blacks
    and white balance from the histogram. It moves the sliders, so what
    it did can be seen and changed.
17. **The histogram, live**: red, green and blue overlaid, with
    luminance as a line over them, at the top of the panel. It follows
    every slider as it moves. Small triangles at either end light when
    shadows or highlights clip; holding one marks the clipped pixels on
    the picture (decision 7).
18. **Before and after**: hold \ (or the button under the histogram) to
    see the original; let go to see the edit.
19. **Undo and redo** (Ctrl Z, Shift Ctrl Z): every change, a slider
    drag being one step.
20. **Save Copy**: the edited picture is written beside the original as
    "Harbour (edited).jpg", in the original's format and quality. The
    header says where it went. The copy keeps the edit, so opening it
    again shows the sliders where they were, and **Save** then rewrites
    it.
21. **Save As Copy…**: the same through the Save window: another name,
    place or format.
22. **Replace Original**: the edited picture takes the original's name;
    the original goes to the Trash, where Put Back can still restore it.
23. **Export…**: Paint's Export sheet (`exportsheet.lua`): PNG, JPEG or
    WebP, a size, a quality, and whether the camera's facts and the place
    go with it (the place is off by default).
24. **Revert to Original**: on an edited copy, the sliders return to
    nothing and the original's pixels are shown; Save then writes that.
25. **Leave without saving**: Escape, or Cancel in ⋮. If something
    changed, a sheet asks: "Discard your changes to Harbour.jpg?" with
    Cancel and Discard.

### Left out, on purpose

- **A library.** Photographs are files in folders, found by attributes
  (`photoedit.md`). Sorting by date taken comes from the Library kit's
  attributes (decision 9), which Tracker and Search share.
- **Curves, levels, HSL by hue, colour grading, masks, healing, layers,
  text.** These are Paint's. *Edit in Paint* carries the photograph over
  with the edit live.
- **Animated GIF and WebP playback.** The first frame, as today
  (`pictures.md`, *Animation*). A later step if wanted.
- **RAW files.** Paint's P11 brings LibRaw into the Picture Kit. When it
  does, the viewer opens a RAW at its embedded preview and develops it
  with the same sliders. No work of the viewer's own.
- **Printing.** Kosmos has no printing yet.
- **Ratings, tags and albums.** They would be attributes, as Music's
  ratings are; a separate request if Diego wants them.

---

## 3. What it is made of

**The application is the thinnest layer.** Each piece was asked the two
questions: does another application want this, and does something already
supply it? Most of the answers are "Paint planned it", and the viewer is
the second user that makes each one a kit.

### Every piece, and what supplies it

| Piece | Supplied by | New, grows, or as it is |
|---|---|---|
| The window: header, ⋮, sheets, panel cards, sliders, segments, buttons | the UI kit, `ui.lua`; ⋮ and every menu by the window manager (`win:open_menu`, `hig.md` 4.6) | as it is |
| The picture on screen, drawn with no copy | `ui.lend_picture` and `gc:lent`, a surface lent to the painter, as Paint's canvas and Cut's viewer | as it is |
| Thumbnails in the filmstrip | the kit's `thumb:WxH:` names (`ui.lua`, decoded once in the window's process, 64 kept) | grows: a JPEG's thumbnail from its EXIF when it has one, so 48 photos of 24 megapixels are not 48 full decodes |
| The folder's pictures, in order | `files.entries` (attributes with each name), `filetypes.lua` for which kinds are pictures | as it is |
| **Date taken, camera, size, as attributes** | **the Library kit**, `library.lua`, given picture kinds: `photo:taken`, `photo:camera`, `photo:w`, `photo:h`, read once and again only when the file changes, as `audio:` facts are | **grows** - Tracker's columns, Search's index (`search.md`), Automations |
| A picture added to the folder | `win:watch_folder` (`pulses.md`) | as it is |
| Open, Save As | `panel.lua` | as it is |
| Move to Trash, Put Back | `files.to_trash`; the banner by `notify.lua` with one action | as it is |
| Open With | `filemenu.lua`'s `with` list, from `filetypes.lua` | as it is |
| Set as Wallpaper | the window manager's `wallpaper` message | as it is |
| Copy | `wmproto.copy_kinds{ picture = surface }`, the picture in a region | as it is |
| Show in Maps | Maps | **grows**: Maps takes a place on its command line (`--at lat,lon`); today it takes a region file |
| **The Develop recipe**: its parameters declared once (name, range, default, unit, section), the recipe read from and written to attributes and to a `.paint`'s Develop layer, Auto from a histogram's bins | **`develop.lua`**, on `params.lua` | **new, shared** - Paint's Simple view and its *Develop* layer stand on it (*Changes Paint's design should make*) |
| Slider rows, drawn from the declaration | `params.lua` | Paint's P0, in its lane now |
| Undo and redo, a drag as one step | `undo.lua` | Paint's P0 |
| The Export sheet | `exportsheet.lua` | Paint's P0 |
| **The preview pyramid, the view's ring of three, level 0 made behind, neighbours kept** | **the Canvas Kit**: the photograph as a one-layer document with a Develop adjustment above it | Paint's P1, in its lane now |
| Exposure, contrast, highlights and shadows, whites and blacks, temperature and tint, vibrance and saturation, a Look's LUT | the Graphics Kit, `grade.c` | Paint's P0 (Cut's design) |
| Sharpness (unsharp mask), noise reduction, vignette | the Graphics Kit, `effects.c` | Paint's P0 |
| The histogram, drawn into a small surface | the Graphics Kit, `scopes.c` | Paint's P0 |
| Straighten, crop, zoom steps, the fitted view | the Graphics Kit, `resample.c` | Paint's P0 |
| Looks | `.look` files, Paint's and Cut's | as Paint defines them |
| **Reading and writing pictures**: decode at a scale, encode at a quality, colour profiles | the Picture Kit, `picture.h`, over libjpeg-turbo, libpng, libwebp, libavif and skcms | Paint's P2; **grows**: decode at 1/2, 1/4 or 1/8 for a JPEG (libjpeg-turbo does this natively) |
| **EXIF**: orientation, camera, lens, exposure, date, place, the embedded thumbnail; the orientation tag rewritten in place | **`exif.c`, the Graphics Kit** | **new, shared** - the Picture Kit's `picture_probe`, Tracker's previews, the Library kit's facts, Camera's save |
| Edit in Paint | `paintdoc.lua`: a new document from a picture and a recipe | grows: `paintdoc.from_picture(path, recipe)` |
| The family's image | `media.elf`, as Music and Video are | as it is (decision 4) |

**Near misses, so they are not copied:**

- **`gfx.encode_png`** writes screenshots. The viewer writes through the
  Picture Kit, which keeps profiles, metadata and 16 bits. Paint's
  design already records the two PNG writers as one defect to close; the
  viewer adds no third.
- **`stb_image_write.h`** is in `runtime/upstream/stb` and has a JPEG
  writer. Using it would put a second JPEG encoder in the tree beside
  libjpeg-turbo's. Decision 4 is where this is decided.
- **`blur.c`'s box blur** is what glass is frosted with. Sharpness and
  noise reduction need `effects.c`'s exact Gaussian and its own
  filters, as Paint's design says.
- **`stretch`**, the desktop's scaler, draws today's fitted picture. It
  stays the desktop's. The viewer's zoom steps and its fit come from
  `resample.c`, which gives the same answer Paint's view does.

### The doors

```lua
local develop = use("/Kosmos/Libraries/develop.lua")
local r = develop.new()               -- every parameter at its default
r = develop.read(words)               -- or the recipe an edited copy keeps
develop.set(r, "exposure", 0.35)      -- clamped to its declared range
develop.auto(r, hist)                 -- from scopes' bins
develop.line(r)                       -- "exposure=0.35 look=Warm", for photo:develop
develop.struct(r)                     -- the Develop layer, in canvas.h's struct

local k = use("media.elf")
local facts = k.picture.probe(path)   -- kind, size, orientation, camera, place
local c = k.canvas.open{ w = facts.w, h = facts.h, depth = 8, budget = bytes }
c:place(1, k.picture.read(path, { scale = 4 }))   -- level 2 first
c:place(1, k.picture.read(path))                  -- then level 0, on a worker
c:set(develop.layers(r))              -- the photo and its Develop layer
local v = c:view{ out = region, w = 1400, h = 900, frames = 3 }
v:look(x, y, zoom)                    -- what is visible
v:frame()                             -- the newest slot, lent to the picture
v:histogram(surface)                  -- scopes.c over the same slot
k.picture.write(c, { path = to, kind = "jpeg", quality = q, metadata = keep })
k.picture.set_orientation(path, 6)    -- two bytes rewritten, nothing re-encoded
```

### Where the code lives, and which process

- **An installed application** in `user/installed/PhotoViewer/`, its
  Lua named with `-- kosmos: image media`, as Music and Video are
  (decision 4). Its program name stays `photo`, so `photo x.jpg` and
  every file type that names it keep working.
- **One process.** The window is Lua on the main thread. The Canvas Kit
  runs its render thread and workers, as in Paint: the render thread
  grades the view's level into the ring; the workers decode, make the
  pyramid, make level 0 when the pointer rests, and encode a save at
  LOW.
- **Today's `user/bin/apps/photo.lua` retires** at V1, and its file
  types move to the new one.

### What is C and what is Lua

- **Lua**: the window, the modes, the folder's list and its order, the
  crop frame's handles (which handle is under the pointer, what a drag
  means), the recipe (`develop.lua`), attributes, keys and menus. All
  structure.
- **C**: every pixel. Decoding, encoding, EXIF's bytes, the pyramid,
  grading, sharpening, noise reduction, vignette, straightening,
  resampling and the histogram. Pixel loops in GCC's vector types, as
  `gfx.c`'s blend is written, each with a scalar reference a host test
  holds it to.

### What travels in a region and what in a message

(`CLAUDE.md`, *Control by message, data by shared memory*.) Nearly all
of it is inside one process; the rule still decides the shape.

- **The file** is read into pages (`regions.lua`) and decoded from
  there, so its bytes never become a Lua string.
- **The pixels** live in the Canvas Kit's tiles and pyramid, never in
  Lua (`gfx.md` 19.1).
- **The view** is a ring of three surfaces in a region, one writer (the
  render thread) and one reader (the window), as Paint's and Cut's are.
- **The recipe** crosses from Lua into the Canvas Kit as `canvas.h`'s
  fixed struct for a Develop layer, built by `develop.struct`, copied
  whole by `c:set`. About 30 fields, a few hundred bytes.
- **The histogram** is drawn by `scopes.c` into a 256 by 96 surface the
  panel shows. Its bins reach Lua only for Auto: 4 by 256 numbers, once
  a press.
- **The recipe on disk** is one attribute, `photo:develop`, of the values
  that were changed (`exposure=0.35 look=Warm strength=0.80`), beside the
  frame's. All of a copy's attributes are 683 bytes at their longest, of
  the 1024 a `setattr` carries. A drive that keeps no attributes (a FAT stick) gets the
  edited copy's pixels and no recipe; the copy is still a correct
  picture.
- **A save** goes out in pieces through `picture_io` and
  `DISK_OP_WRITE_AT`, never assembled whole.
- **Copy** puts the full-size picture in one region for the clipboard.
- **Wallpaper, Open With, Trash, Maps** are one-shot messages.

---

## 4. The busiest path: a slider dragged on a 24-megapixel photo

The case: a photograph of 6000 by 4000 pixels, an 8-bit JPEG; the window
1400 by 900, showing the photo fitted, at 22%; the Adjust panel open, so
the picture's area is about 1080 by 720 (0.8 megapixels). Someone drags
Exposure. A frame is 16.7 ms. **Numbers not measured are labelled as
estimates**, and the M700 measures each one at its step; QEMU's numbers
are regression numbers only (`CLAUDE.md`).

### The preview pyramid

When the photo opens, the Canvas Kit keeps it at level 0 and at levels
each half the last:

| Level | Size | 8-bit RGBA |
|---|---|---|
| 0 | 6000 × 4000 | 96 MB |
| 1 | 3000 × 2000 | 24 MB |
| 2 | 1500 × 1000 | 6 MB |
| 3 | 750 × 500 | 1.5 MB |

**The view works from the smallest level at least as large as what is
seen**: level 2 at Fit in this window. Cropping and straightening are
applied while the view's base is made, and that base (level 2,
resampled to the window's 1080 by 720) is kept until the zoom, the pan,
the crop or the angle change. A slider changes none of those, so a drag
grades only that base.

### One frame of the drag

1. **The pointer moves**; `ui.slider` paints its knob and value at once
   (*Instant feedback*). `params.lua` names the field; `develop.set`
   clamps it. Microseconds.
2. **`c:set`** copies the Develop struct, a few hundred bytes.
3. **`grade.c` builds its tables**: one 4096-entry curve per channel
   holding exposure, contrast, whites, blacks and the Look's strength,
   and a 3 by 3 matrix holding temperature, tint and saturation.
   *Estimated* under 0.1 ms.
4. **The render thread grades the base**: 0.8 megapixels, in bands over
   the workers. Per pixel: the matrix, three table lookups, vibrance (a
   weight by how saturated the pixel already is), and highlights and
   shadows through a blurred luminance mask made once from level 4 and
   sampled bilinearly. *Estimated* 1 to 2 ms on four cores with vector
   lanes.
5. **Detail, at the view's scale**: sharpness as an unsharp mask with its
   radius divided by the view's scale, noise reduction the same way.
   *Estimated* 1.5 to 3 ms when either is non-zero, nothing when both are
   zero. At Fit this shows what sharpening does to what is seen; the
   true effect on the full-size pixels shows at 100%, as Lightroom
   shows it.
6. **Vignette**: one multiply by a radial weight. Under 0.5 ms.
7. **The histogram**: `scopes.c` counts the graded slot, 0.8 megapixels
   into 4 by 256 bins, and draws them into the panel's surface.
   *Estimated* 0.5 to 1 ms on one core.
8. **The slot goes into the ring**; the window lends it, the picture and
   the histogram are painted, and the compositor puts them on the
   screen. *Estimated* 2 to 3 ms on the M700.

**About 6 to 10 ms a frame, estimated**, inside the 16.7. **Where the
time goes**: the compositor's share and the detail filters. The grade
itself is the cheap part, because it runs on a twentieth of the pixels.

### When the pointer rests, and when it lets go

- **At Fit, nothing more is needed**: what is seen is exact for its
  size, but for the sharpening note above.
- **Zoomed in**, the workers grade the visible tiles of a nearer level,
  down to level 0, most visible first, after two still frames. A new
  value cancels the tiles not yet done. *Estimated* 30 to 60 ms for a
  window's worth at 100%.
- **Letting go** makes one undo step, *Exposure*.

### Saving

Level 0 is graded in full on the workers at LOW, then encoded:
*estimated* 60 to 100 ms for the grade and detail of 24 megapixels on
four cores, and 150 to 250 ms for libjpeg-turbo's encoder. The sub-line
says "Saving…" and then "Saved as Harbour (edited).jpg". The window stays
usable throughout.

### Opening, and stepping through a folder

1. **`picture_probe`** reads the header and the EXIF (*estimated* about
   1 ms): kind, size, orientation, and the embedded thumbnail's place.
2. **The thumbnail, or a 1/8 decode, shows first.** A JPEG decoded at 1/8
   by libjpeg-turbo skips most of the work, *estimated* 15 to 30 ms for
   24 megapixels. The picture appears sharpening as the next levels
   arrive.
3. **Level 2** by a 1/4 decode, then **level 0** in full, *estimated*
   150 to 250 ms on one worker; the pyramid's other levels from it.
4. **The neighbours are made ahead**: the next and previous pictures at
   the view's level only (6 MB each), so Right shows the next picture
   in the frame after the key. Their level 0 is made only if they are
   shown long enough to be zoomed or edited.

**Memory**, for this case: 96 + 32 MB for the photo and its pyramid,
12 MB for two neighbours, 4 MB for the view's ring. A budget from free
memory, as Paint's (`photoedit.md`, *Large images*), and past it level 0
is dropped and made again when needed.

---

## 5. Decisions - agreed

**Agreed 6 December 2026, the mockup and all eleven as recommended** (Diego: "Image viewer new mockup is perfect", then "All as recommended").

Each has a recommendation, marked, which is the first option.

1. **The name.** *Photo Viewer*, as today (recommended): it says what it
   is, and `photoedit.md` keeps *Photos* free for a library if one is
   ever designed. *Or Photos*, the name macOS and Windows use, which
   would then grow into the library. *Or Pictures*.
2. **What happens to the file.** (recommended) **Save Copy** writes the
   edit beside the original; the copy carries the recipe and the
   original's name as attributes, so it reopens editable and Revert
   works; **Replace Original** in ⋮ puts the edit in the original's
   place and the original in the Trash. Nothing is lost by default, and
   every other application sees real pixels. *Or the recipe only*, kept
   as attributes on the original and turned into pixels on Export, as
   Shotwell and Photos do: no extra files, but Tracker, the wallpaper
   and Mail would all show the unedited picture. *Or overwrite on Save*,
   as Preview does, with the original moved to the Trash.
3. **Rotation.** (recommended) A rotation or flip in viewing mode is
   written to the file at once: a JPEG by its orientation tag, losslessly,
   and a PNG rewritten, which is lossless too. A lossy WebP is offered as
   a copy. Loupe, Windows and Preview all turn the file itself. *Or a
   rotation is an edit like the rest*, saved as a copy.
4. **Which image it runs in.** (recommended) **`media.elf`**, as Music
   and Video: the Picture Kit is its one door for reading, writing, EXIF
   and profiles, and it shares the Canvas Kit with Paint. A `FULL=0`
   image has no viewer; Tracker's Quick Look still shows pictures. *Or
   the system image*, with `gfx`'s decoders and stb's JPEG writer: always
   present, but a second JPEG encoder and no colour profiles. *Or the
   system image for viewing only*, with every edit handed to Paint.
5. **The edit is Paint's Develop layer.** (recommended) One recipe,
   declared once in `develop.lua`, with the same names and ranges in
   both applications; *Edit in Paint* opens a `.paint` with the
   photograph and that recipe as its live Develop layer, and a Look
   saved in either is the same file. *Or a viewer recipe of its own*,
   and *Edit in Paint* opens the saved pixels.
6. **Which sliders.** (recommended) Light (Exposure, Contrast,
   Highlights, Shadows, Whites, Blacks), Colour (Temperature, Tint,
   Vibrance, Saturation), a Look with Strength, Detail (Sharpness, Noise
   reduction), Vignette, and Auto. Curves, levels, HSL and grain stay
   Paint's. *Or fewer*, as Preview: no Look, no whites and blacks. *Or
   all of Paint's Simple view*, which would make the two the same
   panel.
7. **The histogram.** (recommended) Red, green and blue overlaid with
   luminance as a line, and the two clipping triangles that mark the
   clipped pixels while held. *Or luminance alone*, as a camera's back
   shows it. *Or an RGB parade*, three side by side, which is Cut's scope
   and wider than the panel.
8. **Working depth.** (recommended) The source's depth: an 8-bit JPEG
   stays 8-bit in the tiles, and `grade.c`'s tables do their arithmetic
   at 16 bits, which keeps banding away for a viewer's range of
   adjustment. A 16-bit PNG or TIFF stays 16. *Or always 16-bit*, which
   doubles the memory (192 MB at level 0 for this case) for skies pushed
   hard.
9. **The folder's order.** (recommended) By name, as Tracker shows it,
   with *Sort by Date Taken* in ⋮ from the Library kit's `photo:taken`
   attribute, which Tracker and Search then read too. *Or by date taken
   always*. *Or by date taken read from each file as the folder opens*,
   with no attribute: slower on a large folder and invisible to the rest
   of the system.
10. **Delete.** (recommended) Delete moves the picture to the Trash at
    once, with a banner offering Put Back: the Trash is already the safe
    place. *Or a sheet asks first*, every time.
11. **Where it sits in the order.** (recommended) V1 to V3 now: they
    need only today's decoders and the new `exif.c`, and they give the
    HIG window, browsing, full screen, the slideshow, Info and upright
    phone photos. V4 onwards after Paint's P0 to P2, which its lane is
    building. *Or wait*, and build it all after P2.

---

## 6. Steps

Each step ends in something checked. Test pictures are made at the
test's start by Python from known pixels, as `tools/picture_fixtures.py`
makes them; EXIF fixtures are written by the test from known tags. None
of Diego's photographs go into the repository. Every check has a control
that must fail. The suites are x86-64 (`CLAUDE.md`, *x86-64 only, for
now*) and name their subjects in `tools/suite_subjects.py`.

- **V1. The window, to the HIG, and browsing.** `user/installed/PhotoViewer/`
  in `media.elf`; today's `photo.lua` retires.
  - The header: previous and next, the name, "12 of 48", the tools, ⋮
    with every command that works (`win:open_menu`).
  - The folder's pictures by name; Right, Left, the wheel; the
    filmstrip by `thumb:` names; a picture added appears
    (`win:watch_folder`).
  - Zoom as agreed on 7 October: the four commands, Ctrl and the wheel
    about the pointer, drag to pan, double-click.
  - Move to Trash with Put Back, Open With, Set as Wallpaper, Copy.
  - Host test, `tools/test_photos.lua`: the browse model on the Mac's Lua
    (the list from a folder's entries, non-pictures left out, the order,
    stepping past either end, the index after a deletion).
  - Suite `x86-photos`: a folder of five generated PNGs; the window
    steps through them and the picture's pixels at known points are held
    to each fixture; at Actual Size one pixel is held exactly; Delete
    leaves four and the fifth in the Trash.
  - Control: a fixture folder named so its order is reversed must fail
    the order check; a pan of 10 pixels must change the sampled pixel.
- **V2. Info, and upright photos.** `exif.c` in the Graphics Kit.
  - The orientation applied on decode; the Info panel's cards; *Show in
    Maps* once Maps takes `--at` (grown in the same step).
  - The Library kit given picture kinds and `photo:` facts.
  - Host test, `tools/test_exif.c`, natively and through Rosetta:
    fixtures with every orientation, both byte orders, a GPS block and a
    thumbnail, held to the tags written; a truncated and a hostile IFD
    (offsets past the end, a loop) refused. The Mac's `sips` reads the
    same fixtures as a second opinion.
  - In the suite: a JPEG with orientation 6 shows its known top-left
    colour at the top left.
  - Control: the same JPEG with orientation ignored must fail that pixel
    check.
- **V3. Full screen and the slideshow.**
  - The bar that comes and fades; the cross-fade; 3, 5 and 10 seconds;
    Space, the arrows, Escape.
  - In the suite: full screen covers the screen's size; the slideshow
    shows three pictures in order, waited for by the window's
    "photo: showing" lines rather than by seconds.
  - Control: the slideshow paused must not advance within the same wait.

**V1 to V3 need nothing of Paint's.** The rest stands on P0 to P2.

- **V4. The picture through the Canvas Kit.** The pyramid, the view's
  ring, the 1/8 and 1/4 decodes first (the Picture Kit's `scale`, grown
  here), the neighbours made ahead.
  - Suite: a generated 24-megapixel fixture opens; the first picture
    shown and the finished one are held to the host's resample of the
    fixture at that size.
  - Measured on the M700: open to first picture, and Right to the next
    picture shown.
  - Control: a neighbour not made ahead must show a later frame count
    for Right than one that was.
- **V5. Adjust and the histogram.** `develop.lua`; the panel from
  `params.lua`; `grade.c`, `effects.c`, `scopes.c`; Auto; before and
  after; undo.
  - Host test, `tools/test_develop.lua`: the recipe round-trips through
    attributes; an attribute out of range or of the wrong type is
    clamped or refused; Auto from known histograms gives known values.
  - Suite `x86-photos-adjust`: Exposure +1 set by the control's name
    (`automations.md`, every control scriptable by its name), and the
    pixel at a known point held to the host reference grade of the
    fixture; the histogram of a half-black, half-white fixture shows two
    equal spikes at the ends.
  - The drag measured under `-icount` as a regression number, and on the
    M700 from the event to the slot.
  - Control: a fixture split three to one must not give equal spikes.
  - **Built 26 December (0.12.416)**, ahead of V4. The pixels are
    `gfx/develop.c`, one pass over the picture in vectors, through
    `picture.develop`; the recipe, the Looks and Auto are `develop.lua`; the
    panel is `adjustview.lua`; and `photoedit.lua` holds one edit, with one
    undo list, that Crop and Adjust both change. The key is A, and `\` shows
    before and after. What differs from the design above:
    - Shadows and Highlights follow each pixel's own light rather than a
      blurred mask of it.
    - The picture is developed on the window's thread at the size it is
      shown. V4's ring and levels are not needed for it.
    - **Zoom, 27 December (0.12.485)**: with Photo Viewer's own keys, wheel,
      double click and menu. Zoomed in, only the part in sight is developed,
      from the full picture's pixels; `gfx_develop` is told where the part
      is, so its vignette is the whole picture's. The histogram and the
      Looks stay the whole picture's. Sharpness at the view's own edge has
      no neighbour to look at, so its last pixels can differ slightly.
    - Noise reduction softens differences under 6% from a small blur; it is
      no edge-preserving filter.
    - The histogram evens each channel over five values, since a slider
      leaves gaps between them that were drawn as teeth. Clipping is counted
      before that.
    - Before is held with the pointer. `\` switches, because a window is not
      told when a key goes up.
- **V6. Crop, straighten, rotate and flip.** On `resample.c`.
  **Rotate and flip of a JPEG built 24 December (0.12.409)**, ahead of V4
  and V5 since they need none of Paint's kits: `gfx_exif_turn` in
  `exif.c`, `pictures.turn`. **A PNG, 25 December (0.12.413)**:
  `picture_turn` in the Picture Kit, so Photo Viewer runs in `media.elf`
  (decision 4), and in the system's image, without PNG turns, where that
  is not installed. **Crop and straighten, 25 December (0.12.414)**:
  `picture_cut` turns, straightens and cuts in one pass, `cropframe.lua`
  is the frame's sums, `cropview.lua` the mode. `resample.c` is not used:
  it changes a size and does not turn. *Classic*, 3:2, is a sixth ratio,
  from item 14's list; the drawing has five.
  - Suite: a crop to a known rectangle at angle 0 shows exactly the
    fixture's rectangle; four rotations by 90 return identical pixels;
    a flip twice the same.
  - Control: a crop off by one pixel must fail the rectangle check.
- **V7. Saving.** Save Copy, Save, Save As Copy…, Replace Original,
  Revert to Original, Export…, the discard sheet, and the lossless
  rotation.
  **Save Copy and the discard sheet, 25 December (0.12.414)**:
  `picture_crop`. A JPEG copy is written at quality 95. A JPEG or a PNG
  keeps the camera's facts, less its thumbnail, which would show what was
  cut away; a WebP copy does not keep them yet. A kind the kit does not
  write is saved as a PNG. The attributes are `photo:original`,
  `photo:orientation`, `photo:angle` and `photo:crop`.
  **Save, Save As Copy, Replace Original and Revert, 25 December
  (0.12.415)**: `photosave.lua`, on the window's worker. Two more attributes,
  `photo:was` (the original's bytes, orientation and size) and `photo:bytes`
  (the copy's), say whether either file was changed since; if one was, or
  the original is gone, the copy is cropped as a picture of its own and the
  viewer says so. A lossless turn of a copy turns its recipe too. Save
  writes beside the copy first and then into it, so its attributes stay.
  *Replace Original* also puts the edited copy it began from in the Trash,
  and keeps the original's other attributes.
  **Export…, 26 December (0.12.417)**: Shift Ctrl E, over an edit, which
  stays open, or over the picture as it is. `exportsheet.lua` is the sheet
  of `photoedit.html`, for Paint and Cut as well: name, folder, format,
  size, quality, and *Camera and date* and *Location*, which starts off
  every time. The size under *File* is the file's own: it is made on the
  window's worker and not written. `picture.crop` takes the size, the
  quality and the facts, and makes a picture smaller with the Lanczos
  filter, never larger. Leaving the place out clears the GPS facts'
  bytes and the maker note, which some cameras write a place into; when
  the result cannot be read again, no facts go at all. A WebP carries the
  camera's facts too, in copies as in exports. What differs from the
  drawing:
  - the long side is a field that is always there, in place of a field
    behind *Custom*;
  - there is no choice of colour, since the kit writes sRGB;
  - a notice says when it is exporting and when it is done, since the
    encoders do not say how far they are, and there is no *More sizes…*
    (Tier 2);
  - an edited copy, while it is only being looked at, is exported from its
    own pixels.
  - Suite: Save Copy writes "(edited)" beside the fixture; read back
    inside Kosmos, its pixels are within JPEG's tolerance of the host
    reference (above 40 dB); its attributes hold the recipe and the
    original's name; the original's bytes are unchanged. A rotated JPEG
    differs from its original in its orientation bytes and nowhere else.
    Replace Original leaves the original's bytes in the Trash.
  - Control: a rotation written by re-encoding must fail the
    "nowhere else" check.
- **V8. Edit in Paint.** Once Paint has reached P4. On 27 December Paint had
  no Develop layer, so this waits for it.
  - Suite: *Edit in Paint* opens a document of two layers, the
    photograph and a Develop layer whose parameters equal the recipe.
  - Control: a recipe changed after opening must not be the one in the
    document.

**The permanent tests**: `tools/test_photos.lua`, `tools/test_exif.c`,
`tools/test_develop.lua`, `tools/test_photoedit.lua`,
`tools/test_exportsheet.lua`, `x86-photos`, `x86-photocrop`,
`x86-photoadjust` and `x86-photoexport`. The
whole gate runs when `exif.c` lands, since the Graphics Kit is shared.

---

## Changes Paint's design should make

These are not made here. They are for the main session to fold into
`photoedit.md`, `photoedit.html` and `photoedit-architecture.html`, if
Diego agrees.

- **`develop.lua` declares the Develop layer's parameters**, once, for
  Paint's Simple view and the viewer. `paintdoc.lua` holds a Develop
  layer by that declaration, and gains `from_picture(path, recipe)` for
  *Edit in Paint*.
- **`exif.c` in the Graphics Kit is the one EXIF reader.** The Picture
  Kit's `picture_probe` calls it, and so do Tracker's previews and the
  Library kit, which are in the system image and cannot reach the
  Picture Kit.
- **`picture_decode` takes a scale** (1/2, 1/4, 1/8 for JPEG through
  libjpeg-turbo's own scaling; a box reduction for the rest), and
  `picture_set_orientation` rewrites a JPEG's orientation tag in place.
- **The Canvas Kit keeps neighbours**: a document can hold a picture at
  one level only, for the viewer's prefetch, without making level 0.
- **Photo Viewer is already a user** in Paint's table (the Picture Kit,
  `resample.c`, `paintdoc.lua`); it becomes one of `grade.c`,
  `effects.c`, `scopes.c`, `params.lua`, `undo.lua` and
  `exportsheet.lua` as well.

---

## What I could not check

- **Speeds.** Every time above is an estimate. V4 and V5 measure open,
  step and drag on the M700.
- **The other viewers.** Section 1 is from what I know of them, not
  re-read today.
- **That the Canvas Kit, `grade.c` and the rest have the doors drawn
  here.** They are being built in Paint's lane now; the doors are
  `photoedit.md`'s, and V4 and V5 take them as they land.
- **Whether a lent surface holds 60 frames in a kit window** while it
  changes every frame. Paint's P3 measures it first.
