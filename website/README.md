<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# website

The Kosmos website: what Kosmos is, why someone might care, what it does and
how fast, its applications, how to download and install it, its philosophy,
the book and the author. Started on 29 November 2026 and redone the same
day, after Diego found the first version said nothing interesting: "Talk
about features, speed, design, philosophy", "Show screenshot for real apps",
"Multimedia capabilities", "Real browser browsing real Pages", "A how to
download and install section".

Plain HTML, one stylesheet (`style.css`) and one small script (`site.js`, the
menu button on a phone). No framework and no build step. The fonts come from
Google Fonts. Light and dark follow the reader's system setting
(`prefers-color-scheme`); every colour is a token at the top of `style.css`.
Everything else is in this folder, so it can be copied to any static host as
it is.

| Page | What it is |
| --- | --- |
| `index.html` | Home: one sentence and the desktop, four measured numbers, the browser, sound, film and 3D, speed, design, applications, philosophy, and three ways to try it |
| `features.html` | Every part from Nebula up, with the measurements behind it and the ideas that were tried and dropped; the planned items at the end are the ones `docs/roadmap.md` records as agreed |
| `applications.html` | Every application, grouped, with the scene pictures and a picture of each |
| `install.html` | A release in QEMU, building from the source, a USB stick for an x86-64 PC, network boot, and the first keys |
| `philosophy.html` | The four goals in order, the principles and their costs, the principles that were wrong and changed, the lineage |
| `book.html` | The Kosmos Book: the cover, what is inside, a few chapters; it says the book is still being written |
| `author.html` | Diego Cibils, from `book/appendix/author.html` and the back cover, and nothing beyond them |

## Where the numbers come from

Every figure on the site is copied from the project's own record, never
rounded into something new: `CLAUDE.md`, `book/appendix/numbers.html`,
`book/system/media.html`, `docs/gfx.md` §19.14, `docs/smp.md` and
`docs/testing.md` (18.263, 18.283, 18.847 to 18.851). A refresh of a number
starts there.

## Pictures

- `images/scenes/` - the scene pictures the pages are built around, JPEG,
  taken from a running Kosmos and put here by hand. The pages ask for these
  names, and none of them is here yet:

  | File | What it shows | Used on |
  | --- | --- | --- |
  | `desktop.jpg` | The full 1920x1080 screen: JetSki on Wikipedia, the Video Player playing a film, Tracker, three placed windows | home (hero), `og:image` on every page |
  | `browser-wiki.jpg` | JetSki on Wikipedia | home, features, applications |
  | `browser-github.jpg` | JetSki on GitHub | home, applications |
  | `browser-news.jpg` | JetSki on Hacker News | home, applications |
  | `video.jpg` | The Video Player playing Big Buck Bunny | home, applications |
  | `media.jpg` | Groove, the Sound Mixer and Music | home, features, applications |
  | `maps.jpg` | Maps | home |
  | `render.jpg` | A Cafesa3D render | home, features, applications |
  | `flight.jpg` | Flight | home, applications |
  | `work.jpg` | Kosmos Write, the IDE and a Terminal | home, applications |
  | `system.jpg` | System Monitor, This Machine and Packages | home, applications |

  Only `desktop.jpg` has its size written in the page (1920x1080); the
  others take whatever size they come in and scale to their column.

- `images/apps/` - one picture per application, from `book/images/apps/`.
- `images/diego-cibils.jpg` - from `book/images/`.
- `images/cover-front.jpg` - `build/cover-front.png` (the front of
  `docs/bookcover.html`), its left edge cropped, at 900 pixels wide.
- `brand/` - the logo, `assets/brand/*.svg`. The header shows
  `kosmos-lockup.svg` in light and `kosmos-lockup-night.svg` in dark.

The tiled gallery screenshot the first version opened with
(`desktop-gallery.jpg`, `desktop-liquidglass.jpg`) is gone: it showed every
application overlapping, which says little about any of them.

## The book

The pages link to the HTML book at `book/index.html`, and `book.html` says it
is still being written. **The book is not kept in this folder**; it is
copied in when the site is published, without its Markdown:

```
rsync -a --delete --exclude '*.md' book/ website/book/
```

`assets/fonts/` holds the IBM Plex files `book/book.css` asks for, with their
licences, so the copied book finds them at the same relative path. A few
links inside the book point outside it (`../ide/`, `../cafesa3d/`) and do not
resolve here.

There is no PDF of the book on the site; it is not to be published yet.

## Preview

```
python3 -m http.server -d website
```

and open http://localhost:8000/. The book's links work once it is copied in
as above.

## Version

Each page's footer says "Written for Kosmos 0.12.152"; a refresh means
changing it there, in `features.html`'s opening line, and in the note at the
foot of `applications.html`.

## Deploying

Where this goes, and under which domain, is Diego's decision. Nothing has been
published. `docs/index.html` is the older page GitHub Pages serves from this
repository today; this folder does not replace it until he says so.
