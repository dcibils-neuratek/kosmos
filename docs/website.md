<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# The website, made simple, with a film

Asked for on 7 December 2026 (Diego: "We will rework the website today
with a much simpler web and instead of several screenshots we will do a
video récord of kosmos of how it works"). The mockup is `docs/website.html`;
open it through a local server (`python3 -m http.server` at the
repository's top), since it borrows `website/style.css`.

## What changes

- **One page.** The film first, under one line of what Kosmos is; the
  three facts (kernel, desktop, applications); How to run it, as today;
  and a short Who makes it with the links to the book and the source.
- **Pages that go**: Applications, Hardware and Philosophy. What they say
  is in the book, which stays a page of its own. The author's page becomes
  the short section at the foot of the home page. `install.html` goes too:
  building from source is a chapter of the book.
- **Screenshots go.** The home page's mosaic, the 3D, Linux and How it
  works sections and their pictures; `site_shots.py` stops taking them.

## The film

About two minutes, recorded on the M700 by Kosmos's own Screen Recorder
(`record-screen`, `docs/screenrecord.md` R3, built): this is
`screenrecord.md`'s R6. The tour is driven from this Mac over Telnet and
VNC, as the M700's suites are, so it can be recorded again for every
release. The film is cut and given its title cards on the Mac with ffmpeg.

| When | What it shows |
| --- | --- |
| 0:00 | The desktop: the dock, the launcher pad, windows moved and stacked |
| 0:30 | The web in JetSki: Wikipedia, a page scrolled, a second tab |
| 0:50 | Music playing in Music, then a film in the Video Player |
| 1:10 | Files in Tracker: a folder, Info, Open with |
| 1:25 | Writing in Kosmos Write |
| 1:40 | Under the hood: System Monitor with every core, a Terminal |

**Starting up is not in it**: `record-screen` is a program on the desktop,
so it begins once the desktop has; the film opens on the desktop.

**The first try recorded nothing** on the M700: "the film was not kept: no
frame was recorded". The encoder, built with SSE2, wants every plane's
stride a multiple of 8, and at the M700's 1720 by 1440 the colour planes'
was 860; QEMU's 1920 gives 960, which is why its suite never saw it. The
Record Kit's strides are now padded to 16 and 8, `test_record.c` records
1720 by 1440, 1366 by 768 and 1100 by 620 (failing without the change),
and `record-screen` says why a recording ended when its film is not kept.

## Decided, 7 December 2026

One page and the book's page (question 1, as recommended); **a music
track** under the film (question 2), for now Kevin MacLeod's
"Digital Lemonade" (incompetech.com, CC BY 4.0, credited under the film),
and later **a track of our own, made in Groove** (Diego, 7 December 2026:
"For now use the digital Lemonade track but we will create our own in
Groove"); the film in the site as an MP4 (question 3); the
shot list as drawn (question 4).

## The questions as they were asked

1. **The pages**: one page, with the book kept as its own page, as drawn?
   *Recommended: yes.*
2. **Sound**: the recorder takes no sound. Silent, or a music track added
   on the Mac? *Recommended: silent, with title cards*; music needs a
   licence to put on the site.
3. **Where the film lives**: in the site itself as an MP4 (GitHub Pages
   takes files up to 100 MB; two minutes at 1080p is about 30 MB), or on
   YouTube, embedded? *Recommended: in the site*, no third party on the
   page.
4. **The shot list** above, and its length.
