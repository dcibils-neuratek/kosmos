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
detail on a 48-unit grid, which makes the 32 and the 64, and simply on a
24-unit grid, which makes the 16, because at sixteen pixels detail is
noise. The tool writes:

| where | what |
| ----- | ---- |
| `drawn/<name>.svg`, `drawn/<name>-16.svg` | the two drawings, as SVG anyone can open |
| `<name>.png` | 32 by 32, from the detailed drawing |
| `16x16/<name>.png` | 16 by 16, from the simple one |
| `64x64/<name>.png` | 64 by 64, from the detailed one |

The PNGs are rendered by headless Chrome, at exactly their size, when the
tool is run by hand - `python3 tools/icons.py`, or `python3 tools/icons.py
mail folder` for some - and committed, so the build reads them as it read
Haiku's and needs no browser. A renderer of Kosmos's own could draw the
SVGs at any size instead (`roadmap.md`, *Kosmos's own icon set*).

**Every PNG says whose it is**: a `tEXt` chunk after its header carries the
line every Kosmos file opens with, and `tools/assets2c.py` reads it, so the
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
