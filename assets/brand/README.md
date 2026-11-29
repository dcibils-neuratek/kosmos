<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# assets/brand

The KOSMOS logo: the K from the book's cover (`docs/bookcover.html`) and
the name beside it. Drawn on 29 November 2026 after Diego said, of the
cover: "using that cover style we need to create a KOSMOS logo with that K
letter and we should use it on the new login screen". The page that shows
every version and size is `docs/kosmos-logo.html`.

| File | What it is |
| --- | --- |
| `kosmos-k.svg` | The K in colour, for a light ground: stem `#2e5cb8`, arms `#d2553b` |
| `kosmos-k-white.svg` | The K in white, for a dark or coloured ground, or to be tinted |
| `kosmos-lockup.svg` | The K and the name, for a light ground: the name in `#0f1a33` |
| `kosmos-lockup-night.svg` | The K and the name for the Night look and the lock: stem `#7fb0ff`, arms `#ff8a73`, name `#e6eaf2` |

## How they are drawn

The K is the cover's own markup copied as it is: a stem 20 by 76 and two
arms in a box of 100, leaned by `skewX(-10)`. Nothing about its shape was
changed. It is Split, concept 5 of `docs/logos.html`, which Diego chose on
29 November ("i like logo number 5").

The name is KOSMOS in IBM Plex Sans Condensed SemiBold, the cover's title
face, from `assets/fonts/IBMPlexSansCondensed-SemiBold.ttf`. Its glyphs were
turned into SVG paths with fontTools, using the font's own advances and its
K-O and O-S kerning, plus 60 units of tracking in the side-by-side logo
(190 in the stacked one on the page). So no file here needs a font to
render. The capitals are 44 units high beside a K 76 high, centred on the
line where the arms meet.

## Licence

These drawings are Kosmos's own and MIT, like the rest of the tree
(`LICENSE`). The name's outlines come from IBM Plex Sans Condensed, which is
under the SIL Open Font License 1.1 (`assets/fonts/LICENSE.IBMPlexSansCondensed`).
The OFL covers the font as software and allows its glyphs to be used in
artwork such as a logo.

## Carrying them in the image

The build does not read SVG, and these files are not in it yet. What the
desktop draws is PNG: `tools/assets2c.py` puts PNGs into the image's asset
table, `gfx.png` decodes them, and `surface:blend` or `gc:icon` draws them
with their alpha. Vectors become PNGs by hand, with a real browser, at each
size the desktop's scale asks for, as `tools/lineicons.py` does for the line
icons; the PNGs are committed and the build only carries them.

So the lock will need `kosmos-lockup-night.svg` rendered to RGBA PNGs at 460
points wide (the width of the password field on a 1920 by 1080 screen) times
each scale: 460, 575, 690 and 920 pixels wide at 100, 125, 150 and 200 per
cent. The dock's button and About would take `kosmos-k.svg` the same way at
their sizes.
