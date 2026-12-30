<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# assets/icons

**Kosmos's own icons**, in Enamel, the style Diego chose on 1 December
2026: flat colour inside a dark outline, front on, lit from the upper left
in three tones of the icon's own colour, a soft shadow under it and one
accent. They replace the 51 Haiku icons Kosmos carried from September
(Diego, the same day: "apply all the new icons and remove the haiku set").
`docs/icons.html` shows every one at every size; `docs/iconsheet.html` is
how the style was chosen.

**`tools/icons.py` is the source.** Each icon is drawn there twice: in
detail on a 48-unit grid, for sizes above 20 pixels, and simply on a
24-unit grid, for 20 and under, because at sixteen pixels detail is
noise. The tool writes:

| where | what |
| ----- | ---- |
| `drawn/<name>.svg`, `drawn/<name>-16.svg` | the two drawings, which the image carries |
| `<name>.png`, `16x16/`, `64x64/` | pictures of them, for the pages in `docs/` |

**The desktop draws the SVGs**, at whatever size an icon is shown
(`user/lib/pictures.lua`): the simple drawing at 20 pixels and under, the
detailed one above. The PNGs are not in the image. Headless Chrome renders
them when the tool is run by hand - `python3 tools/icons.py`, or `python3
tools/icons.py mail folder` for some.

**Every PNG says whose it is**: a `tEXt` chunk after its header carries the
line every Kosmos file opens with, as each SVG does, so the
icons are covered by `LICENSE` at the root and no licence file sits beside
them. Nothing in an SVG is text, so a renderer without fonts draws them all.

**The names are Kosmos's**: an application's icon is named after the
application (`tracker`, `mail`, `jetski`), a file's after what it is
(`text`, `image`, `pdf`), a place after the place (`home`, `trash`,
`trash-full`). `user/lib/files.lua` maps a file onto one, and a program
names its own in its header - `-- kosmos: icon mail`.

**No game's logo is drawn.** Doom, Quake, Quake III and the Super
Nintendo each have a picture of what the game is - a horned skull, a rune,
a rocket over a pad, a controller - in this set's own manner.

`line/` and `lucide/` are another set, Lucide's line icons, with their own
licence and README.
