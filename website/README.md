<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# website

The Kosmos website: what Kosmos is, why someone might care, what it does and
how fast, its applications, how to download and install it, its philosophy,
the book and the author. Started on 29 November 2026 and redone the same
day, after Diego found the first version said nothing interesting: "Talk
about features, speed, design, philosophy", "Show screenshot for real apps",
"Multimedia capabilities", "Real browser browsing real Pages", "A how to
download and install section".

Plain HTML, one stylesheet (`style.css`) and one small script (`site.js`: the
menu button on a phone, and the tabs of the ways to run it). No framework and
no build step. The fonts come from Google Fonts: Unbounded for titles,
Literata for reading, Schibsted Grotesk for small print and commands. There
is no fixed-width face anywhere, commands included (Diego, 1 December 2026:
"we need stylyzed fonts and non-ai fonts"). Light and dark follow the reader's system setting
(`prefers-color-scheme`); every colour is a token at the top of `style.css`.
Everything else is in this folder, so it can be copied to any static host as
it is.

| Page | What it is |
| --- | --- |
| `index.html` | Home: one sentence and the desktop, four measured numbers, the browser, sound, film and 3D, speed, design, applications, philosophy, and the ways in - a Mac, Windows, a PC of its own - as tabs |
| `applications.html` | Every application, grouped, with the scene pictures and a picture of each |
| `security.html` | How one hacked program is kept from taking over: the application sandbox, Run Virtualized, virtual machines, what works today, the tests and what is missing. The facts are `docs/security.md` |
| `limits.html` | What Kosmos does not do yet |
| `install.html` | Kosmos Launcher on a Mac and on Windows, the release by hand in Terminal (ARM and x86-64), a PC of its own from a stick built from the source (no stick image is released yet), network boot, and the first keys |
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
  taken from a running Kosmos by `tools/site_shots.py` and converted to JPEG:

  | File | What it shows | Used on |
  | --- | --- | --- |
  | `desktop.jpg` | The full 1920x1080 screen: JetSki on Wikipedia, the Video Player playing a film, Tracker, three placed windows | home (hero), `og:image` on every page |
  | `browser-wiki.jpg` | JetSki on Wikipedia | home, applications |
  | `browser-github.jpg` | JetSki on GitHub | home, applications |
  | `browser-lua.jpg` | JetSki on lua.org | home, applications |
  | `video.jpg` | The Video Player playing Big Buck Bunny | home, applications |
  | `media.jpg` | Groove, the Sound Mixer and Music | home, applications |
  | `render.jpg` | A Cafesa3D render | home, applications |
  | `work.jpg` | Kosmos Write, the IDE and a Terminal | home, applications |
  | `system.jpg` | System Monitor, This Machine and Packages | home, applications |

  Only `desktop.jpg` has its size written in the page (1920x1080); the
  others take whatever size they come in and scale to their column.

- `images/apps/` - one picture per application, from `book/images/apps/`.
- `images/app-access-design.jpg`, `images/run-virtualized-design.jpg` - drawings, cut from
  `docs/appaccess.html` (the first without its "Always run virtualized" row, which comes later).
  Replace each with a screenshot when it is built.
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
python3 -m http.server 8777 -d website
```

and open http://localhost:8777/. Diego sees the design this way before
anything is pushed. The book's links work once it is copied in
as above.

## Version

Each page's footer says "Written for Kosmos 0.12.209", the newest release; a refresh means
changing it there, in the note at the foot
of `applications.html`, in the release links of `index.html` and
`install.html`, and in the `?v=` every page puts on `style.css` and
`site.js`, which is what makes a browser fetch them again.

## Deploying

GitHub Pages, at https://dcibils-neuratek.github.io/kosmos/, since 1 December
2026 (Diego: "push the website when ready", then "push it sooner pointing at
185"). `sh tools/site_publish.sh` puts this folder and the book together and
pushes them to the `gh-pages` branch as one commit that replaces the last;
Pages serves that branch. `main` is not touched, so the site can go up
between pushes of the system. Before 1 December Pages served `docs/` from
`main`, whose `index.html` was an older page.

The site points at v0.12.209, which has the ARM and x86-64 files and no stick
image, and at the two launchers, `launcher-v0.2.0` for the Mac and
`launcher-windows-v0.1.0`. Windows goes through the launcher only, so
`run-kosmos-x86.ps1` is no longer needed on the site.
