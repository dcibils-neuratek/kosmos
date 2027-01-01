#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Kosmos's own icons: every one drawn here, written as SVG, rendered to PNG.

    python3 tools/icons.py               # every icon: SVGs, PNGs, the sheet
    python3 tools/icons.py --sheet       # only docs/icons.html
    python3 tools/icons.py folder mail   # only these

**The set is Kosmos's, in the style Diego chose on 1 December 2026** -
"lets go with A, enamel", then, of the detailed drawings, "enamel is much
better now!" (`docs/iconsheet.html`, `roadmap.md` *Kosmos's own icon set*).
Flat colour inside a dark outline, front on, light from the upper left in
three tones of the icon's own colour, a soft shadow under it, one accent.
It replaces the Haiku icons Kosmos carried from September (Diego, the same
day: "apply all the new icons and remove the haiku set").

**Each icon is two drawings.** The detailed one is on a 48-unit grid and
makes the 32 and the 64; the simple one is on a 24-unit grid and makes the
16, because at sixteen pixels detail is noise - which is how every icon set
that reads at small sizes is made, Haiku's included.

**The drawings here are the source**, and what they make is committed:
`assets/icons/drawn/<name>.svg` and `<name>-16.svg`, the vectors anyone can
open; and the PNGs at 16, 32 and 64 in the folders the build has always
read (`assets/icons/`, `16x16/`, `64x64/`), so the kit, the Deskbar and the
size a person picks treat them as they treated Haiku's. A renderer of
Kosmos's own can draw the SVGs at any size later (`roadmap.md`); until then
Chrome draws them here, by hand, because the build must not need a browser.

**Each PNG says it is Kosmos's own**, in a `tEXt` chunk after its header
carrying the line every Kosmos file opens with - `assets2c.py` reads it, so
the About window attributes the icon to Kosmos's LICENSE.

**Nothing uses text inside an SVG**, so a renderer without fonts draws them
all: a letter on an icon is drawn as paths.
"""

import math
import os
import struct
import subprocess
import sys
import zlib

import scratch

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ICONS = os.path.join(ROOT, "assets", "icons")
DRAWN = os.path.join(ICONS, "drawn")
SHEET = os.path.join(ROOT, "docs", "icons.html")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
OWN = "Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE."

O = "#20252e"                       # the outline, every icon's
PAPER, PAPER_SHADE, INK = "#fbfaf6", "#dcd8cc", "#b8c0cc"
YELLOW, WHITE = "#ffd24a", "#ffffff"

# Three tones each: light (lit from the upper left), base, shade.
BLUE = ("#8fb0f0", "#4a7fe0", "#2b57b0")
AMBER = ("#ffd88a", "#f2b84b", "#c98a1f")
RED = ("#ff8a9a", "#e0475f", "#a8283d")
GREEN = ("#8fe0a8", "#2fae5d", "#1e7a40")
TEAL = ("#7fe0e8", "#1fa39a", "#137068")
VIOLET = ("#9b8ef0", "#6b5bd6", "#4b3db0")
GREY = ("#c3c9d1", "#8a94a1", "#5f6a76")
DARK = ("#6b727e", "#4a505b", "#30353d")
SKY = ("#8fd4f6", "#3fb0ea", "#1f7fb5")
ORANGE = ("#ffb27a", "#f07c2a", "#b8561a")
BROWN = ("#e0b483", "#b9814a", "#80542a")

ALL = {}                            # name -> (title, detailed, simple)


def icon(name, title, big, small):
    assert name not in ALL, name
    ALL[name] = (title, big, small)


# --------------------------------------------------------------------------
# Pieces on the 48-unit grid, shared so the set is one family.

SHADOW = '<ellipse cx="24" cy="44" rx="17" ry="2.4" fill="#000" opacity=".18" stroke="none"/>'


def lines(x, y, widths, gap=3.5, colour=INK, w=1.2):
    return "".join('<path d="M%g %gh%g" stroke="%s" stroke-width="%g" fill="none"/>'
                   % (x, y + i * gap, wd, colour, w) for i, wd in enumerate(widths))


def page(inner="", fill=PAPER):
    """A sheet with its corner folded, the shape of every document."""
    return (SHADOW
            + '<path d="M10 4.5h20l9.5 9.5v27.5a2 2 0 0 1-2 2H10a2 2 0 0 1-2-2v-35a2 2 0 0 1 2-2z" fill="%s"/>' % fill
            + '<path d="M9.6 6.5v34.5" stroke="#fff" stroke-width="1.4" fill="none"/>'
            + inner
            + '<path d="M30 4.5V12a2 2 0 0 0 2 2h7.5z" fill="%s"/>' % PAPER_SHADE)


def folder(t, papers=True):
    light, base, shade = t
    p = ('<path d="M5 12.5a2 2 0 0 1 2-2h11l4 4h19a2 2 0 0 1 2 2V39a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2z" fill="%s"/>' % shade)
    if papers:
        p += ('<rect x="9.5" y="13" width="27" height="20" rx="1" fill="#eef2f7" transform="rotate(-4 23 23)"/>'
              '<rect x="11" y="15" width="27" height="20" rx="1" fill="#fff"/>'
              + lines(14.5, 19.5, (14, 18, 11)))
    p += ('<path d="M3.5 21a1.5 1.5 0 0 1 1.5-1.5h38a1.5 1.5 0 0 1 1.5 1.7l-2 18A2 2 0 0 1 40.5 41h-33a2 2 0 0 1-2-1.8z" fill="%s"/>' % base
          + '<path d="M5.2 21.2h37.6l-.3 3H5.5z" fill="%s" stroke="none"/>' % light
          + '<path d="M8 38.5h32" stroke="%s" stroke-width="1.2" fill="none"/>' % shade)
    return SHADOW + p


def window(t=DARK, x=4, y=6, w=40, h=34, screen="#12161c", bar=True):
    """An application's window: a frame, a lit title bar, a screen."""
    light, base, shade = t
    s = ('<rect x="%g" y="%g" width="%g" height="%g" rx="3.5" fill="%s"/>' % (x, y, w, h, base))
    if bar:
        s += ('<path d="M%g %gv-3a3.5 3.5 0 0 1 3.5-3.5h%ga3.5 3.5 0 0 1 3.5 3.5v3z" fill="%s"/>'
              % (x, y + 6.5, w - 7, light))
        s += '<circle cx="%g" cy="%g" r="1.3" fill="%s" stroke="none"/>' % (x + 5, y + 3.3, YELLOW)
    s += ('<rect x="%g" y="%g" width="%g" height="%g" rx="1.5" fill="%s"/>'
          % (x + 3.5, y + (9 if bar else 3.5), w - 7, h - (12.5 if bar else 7), screen))
    return SHADOW + s


def monitor(screen_inner, screen="#0f241a"):
    return (SHADOW
            + '<rect x="20.5" y="33" width="7" height="6" fill="#6b727d"/>'
            + '<rect x="13" y="38.5" width="22" height="3.4" rx="1.6" fill="#8a919b"/>'
            + '<rect x="4" y="5.5" width="40" height="29" rx="3" fill="#4a505b"/>'
            + '<path d="M4.6 8A2.6 2.6 0 0 1 7 6.1h34A2.6 2.6 0 0 1 43.4 8z" fill="#6b727e" stroke="none"/>'
            + '<rect x="7.5" y="9" width="33" height="21.5" rx="1.2" fill="%s"/>' % screen
            + screen_inner)


def gear(cx, cy, r1, r2, teeth):
    pts = []
    for i in range(teeth * 2):
        a = math.pi * i / teeth
        r = r1 if i % 2 else r2
        w = math.pi / teeth * 0.42
        pts.append((cx + r * math.cos(a - w), cy + r * math.sin(a - w)))
        pts.append((cx + r * math.cos(a + w), cy + r * math.sin(a + w)))
    return "M" + "L".join("%.2f %.2f" % p for p in pts) + "Z"


def pencil(cx, cy, angle=40, body=YELLOW, scale=1.0):
    return ('<g transform="translate(%g %g) rotate(%g) scale(%g)">'
            '<rect x="-2.8" y="-15" width="5.6" height="20" fill="%s"/>'
            '<path d="M-2.8 5L0 11.5 2.8 5z" fill="#f2d2a0"/>'
            '<path d="M-.9 9.4L0 11.5.9 9.4z" fill="%s" stroke="none"/>'
            '<rect x="-2.8" y="-17.6" width="5.6" height="2.6" fill="#c3c9d1"/>'
            '<rect x="-2.8" y="-21" width="5.6" height="3.4" rx="1.2" fill="#ff8a9a"/>'
            '</g>' % (cx, cy, angle, scale, body, O))


def star4(cx, cy, r, fill=WHITE):
    k = r * 0.28
    return ('<path d="M%g %gQ%g %g %g %gQ%g %g %g %gQ%g %g %g %gQ%g %g %g %gz" fill="%s"/>'
            % (cx, cy - r, cx + k, cy - k, cx + r, cy, cx + k, cy + k, cx, cy + r,
               cx - k, cy + k, cx - r, cy, cx - k, cy - k, cx, cy - r, fill))


def badge(colour, inner):
    """A file's kind, a coloured tag on its lower left."""
    return ('<rect x="4" y="27" width="22" height="13" rx="2.2" fill="%s"/>' % colour) + inner


# Pieces on the 24-unit grid, for the 16 pixel drawings.

def s_page(inner="", fill=PAPER):
    return ('<path d="M6 2.5h8l4.5 4.5v14a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1v-17.5a1 1 0 0 1 1-1z" fill="%s"/>' % fill
            + inner + '<path d="M14 2.5v4.5h4.5z" fill="%s"/>' % PAPER_SHADE)


def s_folder(t):
    return ('<path d="M3 7.5A1.5 1.5 0 0 1 4.5 6h4.2l2 2h8.8A1.5 1.5 0 0 1 21 9.5v9a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 18.5z" fill="%s"/>'
            '<path d="M3 10.5h18" fill="none"/>' % t[1])


def s_window(t=DARK, screen="#12161c"):
    return ('<rect x="2.5" y="3.5" width="19" height="17" rx="2" fill="%s"/>'
            '<rect x="4.5" y="7.5" width="15" height="11" rx=".8" fill="%s"/>' % (t[1], screen))


def s_lines(x, y, widths, gap=2.5, colour="#7d8794"):
    return "".join('<path d="M%g %gh%g" stroke="%s" stroke-width="1.3" fill="none"/>'
                   % (x, y + i * gap, wd, colour) for i, wd in enumerate(widths))


# --------------------------------------------------------------------------
# Places and files.

icon("folder", "Folder", folder(AMBER), s_folder(AMBER))

icon("home", "Home", folder(BLUE, papers=False)
     + '<path d="M24 22.5l9 7.5h-2.6v8.2h-12.8V30H15z" fill="#fff"/>'
     + '<rect x="22" y="32.5" width="4" height="5.7" fill="%s"/>' % BROWN[1],
     s_folder(BLUE) + '<path d="M12 11.5l4.5 3.8h-1.3v3.7H8.8v-3.7H7.5z" fill="#fff" stroke-width="1"/>')

icon("file", "File", page(lines(13, 17, (21, 21, 14), colour="#d4d8de")),
     s_page())

icon("text", "Text", page(lines(13, 15, (16, 21, 21, 18, 21, 12))),
     s_page(s_lines(8, 10, (7, 8, 6))))

icon("source", "Source code", page(
    '<path d="M13 15h7" stroke="#e0475f" stroke-width="1.6" fill="none"/>'
    '<path d="M21.5 15h9" stroke="#4a7fe0" stroke-width="1.6" fill="none"/>'
    '<path d="M16 19h10" stroke="#2fae5d" stroke-width="1.6" fill="none"/>'
    '<path d="M16 23h6M23.5 23h8" stroke="#6b5bd6" stroke-width="1.6" fill="none"/>'
    '<path d="M13 27h9" stroke="#e0475f" stroke-width="1.6" fill="none"/>'
    + badge(BLUE[1], '<path d="M11.5 30l-4 3.5 4 3.5M18.5 30l4 3.5-4 3.5" stroke="#fff" stroke-width="1.8" fill="none"/>')),
    s_page('<path d="M9 10l-2.5 2.5L9 15M14 10l2.5 2.5L14 15" stroke="%s" stroke-width="1.5" fill="none"/>' % BLUE[1]))

PICTURE = ('<rect x="12" y="14" width="23" height="20" rx="1" fill="#cfe9fb"/>'
           '<circle cx="29" cy="19.5" r="2.6" fill="%s"/>'
           '<path d="M12.6 33.4l6.6-8.4 4.4 4.6 3.4-3 8.4 6.8z" fill="#4fbf6a"/>' % YELLOW)
icon("image", "Picture", page(PICTURE),
     s_page('<rect x="7" y="9" width="10" height="9" fill="#cfe9fb" stroke-width="1"/>'
            '<path d="M7.5 17.5l3-3.5 2 2 1.5-1.2 3 2.7z" fill="#4fbf6a" stroke="none"/>'))

icon("pdf", "PDF", page(lines(13, 15, (21, 21, 16))
                        + badge(RED[1], '<path d="M9 30.5h8M9 33.5h12M9 36.5h6" stroke="#fff" stroke-width="1.8" fill="none"/>')),
     s_page('<rect x="4" y="13" width="11" height="6.5" rx="1" fill="%s"/>' % RED[1]))

icon("html", "Web page", page(lines(13, 15, (21, 21, 16))
                             + '<circle cx="15.5" cy="32" r="8" fill="#2fb8d8"/>'
                             + '<ellipse cx="15.5" cy="32" rx="3.4" ry="8" fill="none" stroke-width="1"/>'
                             + '<path d="M7.5 32h16" fill="none" stroke-width="1"/>'),
     s_page('<circle cx="10" cy="15" r="4.6" fill="#2fb8d8"/>'
            '<path d="M5.4 15h9.2" fill="none" stroke-width="1"/>'))

NOTE = ('<path d="M20 31V16.5l11-2.2V28" stroke="%s" stroke-width="2.4" fill="none"/>'
        '<ellipse cx="17.6" cy="31.4" rx="3.6" ry="2.7" transform="rotate(-20 17.6 31.4)" fill="#e0475f"/>'
        '<ellipse cx="28.6" cy="28.4" rx="3.6" ry="2.7" transform="rotate(-20 28.6 28.4)" fill="#e0475f"/>' % O)
icon("audio", "Sound", page(NOTE),
     s_page('<path d="M10.5 16.5V9.5l5-1v6.5" fill="none" stroke-width="1.4"/>'
            '<circle cx="9.3" cy="16.6" r="1.8" fill="#e0475f"/><circle cx="14.3" cy="15.2" r="1.8" fill="#e0475f"/>'))

icon("font", "Font", page('<path d="M14.5 34l8-21h3l8 21" stroke="%s" stroke-width="3.6" fill="none"/>'
                          '<path d="M14.5 34l8-21h3l8 21" stroke="#6b5bd6" stroke-width="1.6" fill="none"/>'
                          '<path d="M18.5 27h11" stroke="#6b5bd6" stroke-width="2" fill="none"/>' % O),
     s_page('<path d="M8 18l3.5-9h1L16 18M9.4 15h5.2" stroke="%s" stroke-width="1.5" fill="none"/>' % VIOLET[1]))

icon("app", "Application", window(GREY, screen="#eef1f5")
     + '<path d="M24 17l7 7-7 7-7-7z" fill="%s"/>' % BLUE[1]
     + '<path d="M24 17l7 7h-7z" fill="%s" stroke="none"/>' % BLUE[0],
     s_window(GREY, "#eef1f5") + '<path d="M12 9.5l3.5 3.5-3.5 3.5-3.5-3.5z" fill="%s" stroke-width="1"/>' % BLUE[1])

DRIVE = (SHADOW + '<path d="M6 21l5-7.5h26l5 7.5z" fill="#c3c9d1"/>'
         '<rect x="5" y="21" width="38" height="17.5" rx="2.4" fill="#9aa3af"/>'
         '<path d="M5.6 23.4A2.4 2.4 0 0 1 7.4 21.6h33.2a2.4 2.4 0 0 1 1.8 1.8z" fill="#b8c0ca" stroke="none"/>'
         '<rect x="9.5" y="27.5" width="18" height="3.4" rx="1.2" fill="#3a414b"/>'
         '<path d="M9.5 34.5h12" stroke="#6e7883" stroke-width="1.2" fill="none"/>'
         '<circle cx="36.5" cy="29.2" r="2" fill="#7ee08a"/>'
         '<circle cx="8.4" cy="35.4" r=".9" fill="#6e7883" stroke="none"/>'
         '<circle cx="39.6" cy="35.4" r=".9" fill="#6e7883" stroke="none"/>')
S_DRIVE = ('<rect x="3" y="8" width="18" height="9" rx="2" fill="#9aa3af"/>'
           '<path d="M6 14h7" fill="none"/><circle cx="17" cy="12.5" r="1.2" fill="#7ee08a"/>')
icon("drive", "Drive", DRIVE, S_DRIVE)

icon("ramdisk", "Memory", SHADOW
     + '<rect x="4" y="15" width="40" height="18" rx="1.6" fill="#2fae5d"/>'
     + '<path d="M4.6 17.4A1.6 1.6 0 0 1 6 15.6h36a1.6 1.6 0 0 1 1.4 1.8z" fill="#8fe0a8" stroke="none"/>'
     + "".join('<rect x="%g" y="19" width="6.5" height="9" rx=".6" fill="#23262d"/>' % x for x in (8, 17, 26, 35))
     + "".join('<path d="M%g 33v4.5" stroke="%s" stroke-width="1.6"/>' % (x, "#d9a83a") for x in range(8, 42, 3))
     + '<path d="M22 33v4" stroke="none"/>',
     '<rect x="2.5" y="8" width="19" height="9" rx="1" fill="#2fae5d"/>'
     '<rect x="5" y="10" width="3.5" height="5" fill="#23262d" stroke="none"/>'
     '<rect x="10.3" y="10" width="3.5" height="5" fill="#23262d" stroke="none"/>'
     '<rect x="15.6" y="10" width="3.5" height="5" fill="#23262d" stroke="none"/>')

TRASH = ('<path d="M10.5 15.5l2.6 24.6a2 2 0 0 0 2 1.8h17.8a2 2 0 0 0 2-1.8l2.6-24.6z" fill="#7b8794"/>'
         '<path d="M13.4 17.5l2.3 22h3.4l-1.3-22z" fill="#a8b2bd" stroke="none"/>'
         '<path d="M33.6 17.5l-2.3 22h-2.4l1.4-22z" fill="#5f6a76" stroke="none"/>'
         '<path d="M21 19.5l.4 18M27 19.5l-.4 18" stroke="#56606b" stroke-width="1.4" fill="none"/>')
LID = ('<rect x="7" y="10" width="34" height="5.5" rx="1.8" fill="#9aa5b0"/>'
       '<path d="M8 11.6h32" stroke="#c6ced6" stroke-width="1.2" fill="none"/>'
       '<path d="M18.5 10V7.5a1.5 1.5 0 0 1 1.5-1.5h8a1.5 1.5 0 0 1 1.5 1.5V10" fill="none" stroke="%s" stroke-width="2.4"/>'
       '<path d="M18.5 10V7.5a1.5 1.5 0 0 1 1.5-1.5h8a1.5 1.5 0 0 1 1.5 1.5V10" fill="none" stroke="#9aa5b0" stroke-width="1"/>' % O)
S_TRASH = ('<path d="M6 7.5l1 12.5h10l1-12.5z" fill="#7b8794"/>'
           '<path d="M4 7.5h16M9.5 7.5V5h5v2.5" fill="none"/><path d="M10 10.5v6.5M14 10.5v6.5" fill="none"/>')
icon("trash", "Trash", SHADOW + TRASH + LID, S_TRASH)
icon("trash-full", "Trash, with something in it", SHADOW + TRASH
     + '<rect x="12" y="6" width="13" height="10" rx=".8" fill="#fff" transform="rotate(-14 18 11)"/>'
     + '<rect x="22" y="4.5" width="12" height="11" rx=".8" fill="#eef2f7" transform="rotate(12 28 10)"/>'
     + '<path d="M7 15.5h34" stroke-width="2.6" fill="none"/>',
     S_TRASH + '<rect x="8" y="2.5" width="6" height="5" fill="#fff" stroke-width="1" transform="rotate(-12 11 5)"/>')

# --------------------------------------------------------------------------
# Applications.

icon("tracker", "Tracker", folder(BLUE)
     + '<path d="M35.5 35.5l6.5 6.5" stroke="%s" stroke-width="5" fill="none"/>' % O
     + '<path d="M35.5 35.5l6.5 6.5" stroke="#9a6a35" stroke-width="2.6" fill="none"/>'
     + '<circle cx="30" cy="30" r="8.2" fill="%s"/>' % YELLOW
     + '<circle cx="30" cy="30" r="5.8" fill="#d8efff"/>'
     + '<path d="M26.6 28.2a4 4 0 0 1 3.4-2.6" stroke="#fff" stroke-width="1.6" fill="none"/>',
     s_folder(BLUE) + '<circle cx="14" cy="14.5" r="2.8" fill="%s"/><path d="M16.1 16.6l2.6 2.6" fill="none" stroke-width="1.6"/>' % YELLOW)

icon("terminal", "Terminal", window()
     + lines(11, 19.5, (9, 14), colour="#5f6b78", w=1.4)
     + '<path d="M11 27l3.4 2.6L11 32.2" stroke="#7ee08a" stroke-width="1.8" fill="none"/>'
     + '<rect x="17" y="30.6" width="5" height="1.8" fill="#7ee08a" stroke="none"/>',
     s_window() + '<path d="M7 11l2.5 2-2.5 2" stroke="#7ee08a" stroke-width="1.4" fill="none"/><path d="M11 15.5h4" stroke="#7ee08a" stroke-width="1.4"/>')

icon("texteditor", "Text Editor", page(lines(13, 15, (16, 21, 21, 18, 21, 12))) + pencil(33, 27, 35),
     s_page(s_lines(8, 10, (7, 8, 6))) + '<path d="M19.5 9.5l-7 7-1 2.5 2.5-1 7-7z" fill="%s" stroke-width="1"/>' % YELLOW)

icon("writer", "Kosmos Write", page('<rect x="13" y="13.5" width="14" height="3" rx=".6" fill="%s" stroke="none"/>' % BLUE[1]
                                    + lines(13, 21, (21, 21, 21), w=1.2)
                                    + '<rect x="13" y="30" width="9" height="7" rx=".6" fill="#cfe9fb" stroke-width="1"/>'
                                    + lines(24, 31, (10, 10, 7)))
     + pencil(35, 26, 35, body=BLUE[1]),
     s_page('<rect x="7.5" y="8.5" width="7" height="2" fill="%s" stroke="none"/>' % BLUE[1] + s_lines(7.5, 13, (8, 8, 5))))

icon("pdfview", "PDF Viewer", page(lines(13, 15, (21, 21, 16, 21))
                                   + badge(RED[1], '<path d="M9 30.5h8M9 33.5h12M9 36.5h6" stroke="#fff" stroke-width="1.8" fill="none"/>'))
     + '<path d="M38 38l5 5" stroke="%s" stroke-width="5" fill="none"/>' % O
     + '<path d="M38 38l5 5" stroke="#9a6a35" stroke-width="2.6" fill="none"/>'
     + '<circle cx="33" cy="33" r="7" fill="%s"/><circle cx="33" cy="33" r="4.8" fill="#d8efff"/>' % GREY[0],
     s_page('<rect x="4" y="13" width="11" height="6.5" rx="1" fill="%s"/>' % RED[1]) + '<circle cx="17" cy="16.5" r="3" fill="#d8efff"/>')

icon("photo", "Photo Viewer", SHADOW
     + '<rect x="7" y="9" width="30" height="25" rx="1.5" fill="#eef2f7" transform="rotate(-8 22 21)"/>'
     + '<rect x="11" y="12" width="31" height="27" rx="1.5" fill="#fff"/>'
     + PICTURE.replace('x="12" y="14" width="23" height="20"', 'x="14" y="15" width="25" height="20"')
              .replace('cx="29" cy="19.5"', 'cx="33" cy="20"').replace('M12.6 33.4l6.6-8.4 4.4 4.6 3.4-3 8.4 6.8z', 'M14.6 34.4l7-9 4.6 4.8 3.6-3.2 8.6 7.4z'),
     '<rect x="3" y="5" width="18" height="15" rx="1" fill="#fff"/>'
     '<rect x="5" y="7" width="14" height="11" fill="#cfe9fb" stroke-width="1"/>'
     '<path d="M5.5 17.5l3.5-4 2.5 2.5 2-1.5 5 3z" fill="#4fbf6a" stroke="none"/>')

icon("mail", "Mail", SHADOW
     + '<rect x="5" y="15" width="38" height="25" rx="2" fill="#1f7fb5"/>'
     + '<rect x="10" y="7" width="28" height="22" rx="1" fill="#fff"/>'
     + lines(14, 12, (14, 20, 17, 10))
     + '<path d="M5 21l19 12 19-12v17a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2z" fill="#3fb0ea"/>'
     + '<path d="M6.5 38.8L19.5 29.5M41.5 38.8L28.5 29.5" stroke="#1f7fb5" stroke-width="1.3" fill="none"/>'
     + '<path d="M7 23.5l17 10.8 17-10.8" stroke="#8fd4f6" stroke-width="1.2" fill="none"/>'
     + '<circle cx="40" cy="10" r="5.2" fill="#ff5a4f"/>'
     + '<path d="M38 8.4a2.4 2.4 0 0 1 2-1.3" stroke="#ffc2bd" stroke-width="1.3" fill="none"/>',
     '<rect x="3" y="6.5" width="18" height="12.5" rx="1.5" fill="#3fb0ea"/>'
     '<path d="M3.6 7.4l8.4 6.4 8.4-6.4" fill="none"/><circle cx="19.5" cy="6" r="2.6" fill="#ff5a4f"/>')

icon("maps", "Maps", SHADOW
     + '<path d="M5 11l12-4 14 4 12-4v30l-12 4-14-4-12 4z" fill="#d8efc4"/>'
     + '<path d="M17 7v30l14 4V11z" fill="#bfe3a8"/>'
     + '<path d="M5 25c6-2 9 3 14 1s7-6 12-4 8 2 12 0" stroke="#3fb0ea" stroke-width="2.6" fill="none"/>'
     + '<path d="M9 14l6 9 9-3 7 7 7-4" stroke="#fff" stroke-width="1.6" fill="none"/>'
     + '<path d="M29 9.5a6 6 0 0 1 12 0c0 5-6 11-6 11s-6-6-6-11z" fill="#e0475f"/>'
     + '<circle cx="35" cy="9.6" r="2.2" fill="#fff"/>',
     '<path d="M3 6l6-2 6 2 6-2v14l-6 2-6-2-6 2z" fill="#d8efc4"/><path d="M9 4v14M15 6v14" fill="none" stroke-width="1"/>'
     '<path d="M14.5 5a3 3 0 0 1 6 0c0 2.5-3 5.5-3 5.5s-3-3-3-5.5z" fill="#e0475f" stroke-width="1"/>')

icon("xavier", "Xavier", SHADOW
     + '<path d="M8 6h32a4 4 0 0 1 4 4v19a4 4 0 0 1-4 4H22l-9 8v-8H8a4 4 0 0 1-4-4V10a4 4 0 0 1 4-4z" fill="%s"/>' % VIOLET[1]
     + '<path d="M5 12V10a3 3 0 0 1 3-3h32a3 3 0 0 1 3 3v2z" fill="%s" stroke="none"/>' % VIOLET[0]
     + star4(20, 19.5, 8) + star4(31.5, 14, 4, YELLOW)
     + '<path d="M30 23.5c1.5 1 1.5 3 0 4M33.5 21.5c3 2 3 6 0 8" stroke="#fff" stroke-width="1.6" fill="none"/>',
     '<path d="M4.5 4h15a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H11l-4.5 4v-4h-2a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2z" fill="%s"/>' % VIOLET[1]
     + star4(11.5, 10.5, 4.2))

icon("automations", "Automations", SHADOW
     + '<path d="%s" fill="%s"/>' % (gear(21, 25, 11.5, 15, 10), GREY[0])
     + '<circle cx="21" cy="25" r="6" fill="%s"/>' % GREY[2]
     + '<path d="M9 18a13 13 0 0 1 6-6.5" stroke="#fff" stroke-width="1.4" fill="none"/>'
     + '<path d="M33 5l-8 15h7l-3 13 11-17h-7l4-11z" fill="%s"/>' % ORANGE[1]
     + '<path d="M33 5l-3 6" stroke="%s" stroke-width="1.2" fill="none"/>' % ORANGE[0],
     '<path d="%s" fill="%s"/>' % (gear(10.5, 13, 5.6, 7.6, 8), GREY[0])
     + '<path d="M17 2.5l-4 7.5h3.5l-1.5 6.5 5.5-8.5H17l2-5.5z" fill="%s" stroke-width="1"/>' % ORANGE[1])

icon("calculator", "Calculator", SHADOW
     + '<rect x="9" y="4" width="30" height="38" rx="3.5" fill="%s"/>' % DARK[1]
     + '<path d="M9.6 6.6A3 3 0 0 1 12.5 4.6h23a3 3 0 0 1 2.9 2z" fill="%s" stroke="none"/>' % DARK[0]
     + '<rect x="12.5" y="8.5" width="23" height="8" rx="1.2" fill="#c8e6c0"/>'
     + '<path d="M26 12.5h6" stroke="#2f4a2a" stroke-width="2.2" fill="none"/>'
     + "".join('<rect x="%g" y="%g" width="5.2" height="4.6" rx="1" fill="%s"/>'
               % (12.5 + c * 6, 20 + r * 5.6, ORANGE[1] if c == 3 else GREY[0])
               for r in range(4) for c in range(4)),
     '<rect x="5" y="2.5" width="14" height="19" rx="2" fill="%s"/>' % DARK[1]
     + '<rect x="7" y="4.5" width="10" height="4" fill="#c8e6c0" stroke-width="1"/>'
     + "".join('<rect x="%g" y="%g" width="2.6" height="2.4" fill="%s" stroke="none"/>'
               % (7 + c * 3.6, 11 + r * 3.4, ORANGE[1] if c == 2 else GREY[0])
               for r in range(3) for c in range(3)))

icon("camera", "Camera", SHADOW
     + '<path d="M16 11l2.5-4h11l2.5 4z" fill="%s"/>' % DARK[0]
     + '<rect x="4" y="11" width="40" height="27" rx="3.5" fill="%s"/>' % DARK[1]
     + '<path d="M4.6 13.6A3 3 0 0 1 7.5 11.6h33a3 3 0 0 1 2.9 2z" fill="%s" stroke="none"/>' % DARK[0]
     + '<circle cx="24" cy="25" r="10" fill="%s"/>' % GREY[0]
     + '<circle cx="24" cy="25" r="7" fill="#1a2030"/>'
     + '<circle cx="24" cy="25" r="3.6" fill="#3a5a9a"/>'
     + '<path d="M20.6 22a4.4 4.4 0 0 1 3-2" stroke="#fff" stroke-width="1.4" fill="none"/>'
     + '<rect x="35" y="15" width="5" height="3" rx=".8" fill="%s"/>' % YELLOW
     + '<circle cx="9" cy="16" r="1.8" fill="#ff5a4f"/>',
     '<rect x="2.5" y="6.5" width="19" height="13" rx="2" fill="%s"/>' % DARK[1]
     + '<path d="M8 6.5l1.2-2h5.6l1.2 2" fill="%s"/>' % DARK[0]
     + '<circle cx="12" cy="13" r="4" fill="#1a2030"/><circle cx="12" cy="13" r="1.6" fill="#3a5a9a" stroke="none"/>')

icon("groove", "Groove", SHADOW
     + '<rect x="4" y="8" width="40" height="32" rx="3" fill="%s"/>' % DARK[1]
     + '<path d="M4.6 10.6A2.6 2.6 0 0 1 7 8.6h34a2.6 2.6 0 0 1 2.4 2z" fill="%s" stroke="none"/>' % DARK[0]
     + "".join('<circle cx="%g" cy="15" r="2.4" fill="%s"/>' % (x, GREY[0]) for x in (10, 17, 24))
     + '<rect x="29" y="12" width="11" height="6" rx="1" fill="#1a1f27"/>'
     + '<path d="M30.5 16.5l2-2 2 1.5 2-3 2 2" stroke="#7ee08a" stroke-width="1" fill="none"/>'
     + "".join('<rect x="%g" y="%g" width="7" height="7" rx="1.2" fill="%s"/>'
               % (8 + c * 8.4, 22 + r * 8.6, col)
               for r, row in enumerate(((ORANGE[1], RED[1], YELLOW, GREY[0]), (GREY[0], ORANGE[1], GREY[0], SKY[1])))
               for c, col in enumerate(row)),
     '<rect x="2.5" y="4.5" width="19" height="15" rx="1.5" fill="%s"/>' % DARK[1]
     + "".join('<rect x="%g" y="%g" width="3.4" height="3.4" fill="%s" stroke-width=".8"/>'
               % (4.5 + c * 4.2, 8 + r * 5, col)
               for r, row in enumerate(((ORANGE[1], RED[1], YELLOW, GREY[0]), (GREY[0], ORANGE[1], GREY[0], SKY[1])))
               for c, col in enumerate(row)))

icon("music", "Music", SHADOW
     + '<circle cx="19" cy="21" r="15" fill="#23262d"/>'
     + '<circle cx="19" cy="21" r="11.5" fill="none" stroke="#3b3f48" stroke-width="1"/>'
     + '<circle cx="19" cy="21" r="8.5" fill="none" stroke="#3b3f48" stroke-width="1"/>'
     + '<path d="M9 13a13 13 0 0 1 8-5" stroke="#5a606b" stroke-width="1.4" fill="none"/>'
     + '<circle cx="19" cy="21" r="4.6" fill="#ff8a9a"/>'
     + '<circle cx="19" cy="21" r="1.2" fill="#23262d" stroke="none"/>'
     + '<path d="M30 15.5L43 12v4.6L30 20z" fill="#e0475f"/>'
     + '<path d="M30.6 16v19.5M42.4 12.5v17.5" stroke="%s" stroke-width="2.6" fill="none"/>' % O
     + '<path d="M30.6 16v19.5M42.4 12.5v17.5" stroke="#e0475f" stroke-width="1.2" fill="none"/>'
     + '<ellipse cx="27.5" cy="36.5" rx="4.4" ry="3.3" transform="rotate(-20 27.5 36.5)" fill="#e0475f"/>'
     + '<ellipse cx="39.3" cy="31" rx="4.4" ry="3.3" transform="rotate(-20 39.3 31)" fill="#e0475f"/>'
     + '<ellipse cx="26.4" cy="35.4" rx="1.6" ry="1" transform="rotate(-20 26.4 35.4)" fill="#ffb3bf" stroke="none"/>'
     + '<ellipse cx="38.2" cy="29.9" rx="1.6" ry="1" transform="rotate(-20 38.2 29.9)" fill="#ffb3bf" stroke="none"/>',
     '<circle cx="7.5" cy="17.5" r="2.6" fill="#e0475f"/><circle cx="17.5" cy="15.5" r="2.6" fill="#e0475f"/>'
     '<path d="M10.1 17.5V6.5l10-2v11" fill="none"/><path d="M10.1 9.5l10-2" fill="none" stroke-width="2"/>')

icon("video", "Video Player", SHADOW
     + '<rect x="5" y="17" width="38" height="24" rx="2.4" fill="%s"/>' % DARK[1]
     + '<path d="M5.5 19.4A2.4 2.4 0 0 1 7.4 17.6h33.2a2.4 2.4 0 0 1 1.9 1.8z" fill="%s" stroke="none"/>' % DARK[0]
     + '<path d="M5.4 9.6L41 4l1 6.2L6.4 15.8z" fill="#f4f3ef"/>'
     + "".join('<path d="M%g %gl4.6 5.6 4-.6-4.6-5.6z" fill="%s" stroke="none"/>' % (x, y, DARK[1])
               for x, y in ((9, 9), (17.4, 7.7), (25.8, 6.4), (34.2, 5.1)))
     + '<path d="M21 23.5v12l10-6z" fill="%s"/>' % RED[1],
     '<rect x="3" y="9" width="18" height="11.5" rx="1.2" fill="%s"/>' % DARK[1]
     + '<path d="M2.8 5.2l17.6-2.6.6 3.2L3.4 8.4z" fill="#f4f3ef"/>'
     + '<path d="M10.5 11.5v6l5-3z" fill="%s" stroke-width="1"/>' % RED[1])

icon("mixer", "Sound Mixer", SHADOW
     + '<rect x="4" y="6" width="40" height="35" rx="3" fill="%s"/>' % GREY[1]
     + '<path d="M4.6 8.6A2.6 2.6 0 0 1 7 6.6h34a2.6 2.6 0 0 1 2.4 2z" fill="%s" stroke="none"/>' % GREY[0]
     + "".join('<path d="M%g 12v24" stroke="#30353d" stroke-width="2.4" fill="none"/>' % x for x in (12, 20, 28))
     + "".join('<rect x="%g" y="%g" width="7" height="4.6" rx="1" fill="%s"/>' % (x - 3.5, y, YELLOW)
               for x, y in ((12, 26), (20, 15), (28, 21)))
     + '<rect x="34" y="11" width="6" height="26" rx="1" fill="#1a1f27"/>'
     + "".join('<rect x="35.2" y="%g" width="3.6" height="2.2" fill="%s" stroke="none"/>' % (y, c)
               for y, c in ((13, "#ff5a4f"), (16.5, YELLOW), (20, "#7ee08a"), (23.5, "#7ee08a"), (27, "#7ee08a"), (30.5, "#7ee08a"))),
     '<rect x="3" y="3.5" width="18" height="17" rx="1.5" fill="%s"/>' % GREY[1]
     + '<path d="M8 6.5v11M12 6.5v11M16 6.5v11" fill="none" stroke-width="1.2"/>'
     + '<rect x="6.5" y="12" width="3" height="2.4" fill="%s" stroke-width=".8"/>' % YELLOW
     + '<rect x="10.5" y="8" width="3" height="2.4" fill="%s" stroke-width=".8"/>' % YELLOW
     + '<rect x="14.5" y="10.5" width="3" height="2.4" fill="%s" stroke-width=".8"/>' % YELLOW)

icon("cafesa3d", "Cafesa3D", SHADOW
     + '<path d="M24 6l16 8.5v18L24 41 8 32.5v-18z" fill="%s"/>' % ORANGE[1]
     + '<path d="M24 6l16 8.5L24 23 8 14.5z" fill="%s"/>' % ORANGE[0]
     + '<path d="M24 23l16-8.5v18L24 41z" fill="%s"/>' % ORANGE[2]
     + '<path d="M24 23v18" fill="none"/>'
     + '<path d="M8 40l6-3.4M8 40v-6.5" stroke="%s" stroke-width="1.8" fill="none"/>' % RED[1]
     + '<path d="M8 40h7" stroke="%s" stroke-width="1.8" fill="none"/>' % BLUE[1]
     + '<circle cx="38" cy="8" r="5" fill="%s"/>' % SKY[1]
     + '<path d="M35.6 6.4a2.8 2.8 0 0 1 2.4-1.4" stroke="#fff" stroke-width="1.3" fill="none"/>',
     '<path d="M12 3l8 4.3v9.2L12 21l-8-4.5V7.3z" fill="%s"/>' % ORANGE[1]
     + '<path d="M12 3l8 4.3L12 11.6 4 7.3z" fill="%s"/>' % ORANGE[0]
     + '<path d="M12 11.6V21" fill="none"/>')

icon("paint", "Paint", SHADOW
     + '<path d="M24 5C12 5 4 12.5 4 22s7 17 15 17c4 0 4-3.6 3-6s0-5 3.6-5H34c6 0 10-3.6 10-9.4C44 10.4 35 5 24 5z" fill="%s"/>' % BROWN[0]
     + '<circle cx="14" cy="17" r="3.6" fill="%s"/>' % RED[1]
     + '<circle cx="22.5" cy="12" r="3.6" fill="%s"/>' % YELLOW
     + '<circle cx="32" cy="13" r="3.6" fill="%s"/>' % BLUE[1]
     + '<circle cx="12.5" cy="27" r="3.6" fill="%s"/>' % GREEN[1]
     + '<path d="M43 26L30 39" stroke="%s" stroke-width="5" fill="none"/>' % O
     + '<path d="M43 26L30 39" stroke="%s" stroke-width="2.6" fill="none"/>' % BROWN[2]
     + '<path d="M30.5 38.5c-2-1.5-5 0-5.4 3.4 2.6.4 5.8-.4 5.4-3.4z" fill="%s"/>' % VIOLET[1],
     '<path d="M12 3C6 3 2.5 7 2.5 12s3.5 8.5 7.5 8.5c2 0 2-1.8 1.5-3s0-2.5 1.8-2.5H17c3 0 4.5-1.8 4.5-4.7C21.5 6 17.5 3 12 3z" fill="%s"/>' % BROWN[0]
     + '<circle cx="7.5" cy="9" r="1.7" fill="%s" stroke="none"/><circle cx="12" cy="6.5" r="1.7" fill="%s" stroke="none"/>'
       '<circle cx="16.5" cy="7.5" r="1.7" fill="%s" stroke="none"/>' % (RED[1], YELLOW, BLUE[1]))

icon("sketch", "Sketch", page('<path d="M13 30c3-9 6-12 8-8s3 7 6 1 4-9 6-7" stroke="%s" stroke-width="2.4" fill="none"/>' % RED[1]
                              + '<circle cx="17" cy="17" r="3" fill="%s" stroke-width="1"/>' % SKY[1])
     + pencil(35, 26, 35),
     s_page('<path d="M7.5 15c1.5-4 3-5.5 4-3.5s1.5 3 3 .5" stroke="%s" stroke-width="1.4" fill="none"/>' % RED[1])
     + '<path d="M19.5 9.5l-7 7-1 2.5 2.5-1 7-7z" fill="%s" stroke-width="1"/>' % YELLOW)

icon("jetski", "JetSki", SHADOW
     + '<circle cx="24" cy="21" r="16" fill="#2fb8d8"/>'
     + '<path d="M13 11c3-2.6 8-3 10.5-.6 1 1.8-.8 3.8-3 3.8-2.2.1-2.4 3.4-4.6 3.4-2.2 0-3.6-3.2-2.9-6.6z" fill="#4fbf6a"/>'
     + '<path d="M28 9c3.6 0 7.4 2.4 8.6 6-2.4 1.2-3.6 3.4-6 2.4-2.4-1.2-4.6-4.8-2.6-8.4z" fill="#4fbf6a"/>'
     + '<path d="M21 24.5c2.4-1.2 6 0 7.2 2.4 0 3.6-2.4 6.6-4.8 7.8-2.4-2.4-3.6-6.6-2.4-10.2z" fill="#4fbf6a"/>'
     + '<path d="M10.5 14.5a15 15 0 0 1 7-6.5" stroke="#bdf0fb" stroke-width="1.6" fill="none"/>'
     + '<path d="M5 34.5c3.6-3 7.6-3 11.4 0s7.6 3 11.4 0 7.6-3 11.4 0 2.8 2 3.8 2V41H5z" fill="#1f8fb8"/>'
     + '<path d="M6.5 34c3.2-2.4 6.6-2.4 9.9 0s7.6 2.6 11.4 0 7.4-2.4 10.6 0" stroke="#fff" stroke-width="1.5" fill="none"/>',
     '<circle cx="12" cy="11" r="8" fill="#2fb8d8"/>'
     '<path d="M8 7.5c1.5-1 3.5-1 4.5 0-.5 1.5-2 1.5-2.5 3-1.5 0-2.5-1.5-2-3z" fill="#4fbf6a" stroke="none"/>'
     '<path d="M3 18.5c2-1.6 4-1.6 6 0s4 1.6 6 0 4-1.6 6 0V21H3z" fill="#1f8fb8"/>')

icon("doom", "Doom", SHADOW
     + '<path d="M10 14C6 9 6 4 8 2c1 5 4 8 8 9z" fill="%s"/>' % PAPER_SHADE
     + '<path d="M38 14c4-5 4-10 2-12-1 5-4 8-8 9z" fill="%s"/>' % PAPER_SHADE
     + '<path d="M24 9c9 0 15 6 15 15 0 6-3 10-6 12v5H15v-5c-3-2-6-6-6-12 0-9 6-15 15-15z" fill="%s"/>' % RED[1]
     + '<path d="M11 20c1-6 6-10 13-10" stroke="%s" stroke-width="1.8" fill="none"/>' % RED[0]
     + '<path d="M14 22l7 3-1 3.5-6-2z" fill="%s"/>' % YELLOW
     + '<path d="M34 22l-7 3 1 3.5 6-2z" fill="%s"/>' % YELLOW
     + '<path d="M18 34h12l-1.5 3h-9z" fill="#23262d"/>'
     + '<path d="M20 34v2.4M24 34v2.4M28 34v2.4" stroke="#fff" stroke-width="1.2" fill="none"/>',
     '<path d="M5 7C3 4.5 3 2.5 4 1.5c.5 2.5 2 4 4 4.5zM19 7c2-2.5 2-4.5 1-5.5-.5 2.5-2 4-4 4.5z" fill="%s"/>' % PAPER_SHADE
     + '<path d="M12 4.5c4.5 0 7.5 3 7.5 7.5 0 3-1.5 5-3 6v2.5h-9V18c-1.5-1-3-3-3-6 0-4.5 3-7.5 7.5-7.5z" fill="%s"/>' % RED[1]
     + '<path d="M7.5 11l3 1.3-.5 1.5-2.5-1zM16.5 11l-3 1.3.5 1.5 2.5-1z" fill="%s" stroke="none"/>' % YELLOW)

icon("quake", "Quake", SHADOW
     + '<path d="M14 4h20l6 8v26l-6 4H14l-6-4V12z" fill="%s"/>' % BROWN[1]
     + '<path d="M14 4h20l6 8H8z" fill="%s"/>' % BROWN[0]
     + '<path d="M8 12v26l6 4V12z" fill="%s" stroke="none"/>' % BROWN[0]
     + '<path d="M40 12v26l-6 4V12z" fill="%s" stroke="none"/>' % BROWN[2]
     + '<path d="M24 16l-7 9 7 13 7-13z" fill="%s"/>' % ORANGE[1]
     + '<path d="M24 16l-7 9h14z" fill="%s" stroke="none"/>' % ORANGE[0]
     + '<path d="M17 25h14" fill="none"/>',
     '<path d="M7 2.5h10l3 4v12l-3 3H7l-3-3v-12z" fill="%s"/>' % BROWN[1]
     + '<path d="M12 7l-3.5 4.5L12 18l3.5-6.5z" fill="%s" stroke-width="1"/>' % ORANGE[1])

icon("quake3", "Quake III Arena", SHADOW
     + '<ellipse cx="24" cy="36" rx="18" ry="6" fill="%s"/>' % DARK[1]
     + '<ellipse cx="24" cy="35" rx="13" ry="3.8" fill="%s"/>' % ORANGE[1]
     + '<ellipse cx="24" cy="34.6" rx="8" ry="2.2" fill="%s"/>' % YELLOW
     + '<g transform="rotate(35 24 18)">'
       '<path d="M24 2c3 3 4 7 4 12v12h-8V14c0-5 1-9 4-12z" fill="%s"/>'
       '<path d="M24 2c3 3 4 7 4 12h-8c0-5 1-9 4-12z" fill="%s"/>'
       '<path d="M20 22l-4 6h4zM28 22l4 6h-4z" fill="%s"/>'
       '<circle cx="24" cy="16" r="2" fill="#bfe3ff"/>'
       '<path d="M21 26l3 6 3-6z" fill="%s"/>'
       '</g>' % (GREY[0], RED[1], RED[1], YELLOW),
     '<ellipse cx="12" cy="18" rx="9" ry="3" fill="%s"/>' % ORANGE[1]
     + '<g transform="rotate(35 12 9)"><path d="M12 1.5c1.6 1.6 2 3.6 2 6v6h-4v-6c0-2.4.4-4.4 2-6z" fill="%s" stroke-width="1"/>'
       '<path d="M10.5 13.5l1.5 3 1.5-3z" fill="%s" stroke="none"/></g>' % (GREY[0], YELLOW))

icon("flight", "Flight", SHADOW
     + '<path d="M3 36c6-6 10-9 15-6s8 0 12-3 9-2 15 2v10H3z" fill="#4fbf6a"/>'
     + '<path d="M3 40c8-3 14-4 20-2s13 1 22-1v4H3z" fill="#9a7a4a"/>'
     + '<path d="M2 10h44" stroke="none"/>'
     + '<path d="M5 18l30-9c3-1 6 0 6 2s-2 3-5 4L10 22z" fill="#fff"/>'
     + '<path d="M17 15l-5-9h5l10 7z" fill="%s"/>' % BLUE[1]
     + '<path d="M20 18.5l-6 9h5l12-12z" fill="%s"/>' % BLUE[1]
     + '<path d="M5 18l-1-6h4l5 4z" fill="%s"/>' % BLUE[1]
     + '<path d="M35 11.5h3" stroke="#3a5a9a" stroke-width="1.6" fill="none"/>',
     '<path d="M2 18c3-3 5-4.5 7.5-3s4 0 6-1.5 4.5-1 6.5 1V21H2z" fill="#4fbf6a"/>'
     '<path d="M3 9l14-4.5c1.5-.5 3 0 3 1s-1 1.5-2.5 2L5 11z" fill="#fff" stroke-width="1"/>'
     '<path d="M9 8l-2.5-4.5H9l5 3.5zM10 9.5l-3 4.5h2.5l6-6z" fill="%s" stroke-width="1"/>' % BLUE[1])

icon("snes", "Super Nintendo", SHADOW
     + '<path d="M14 12h20a10 10 0 0 1 0 20c-3 0-5-1.5-7-3.5h-6c-2 2-4 3.5-7 3.5a10 10 0 0 1 0-20z" fill="%s"/>' % GREY[0]
     + '<path d="M8 16a10 10 0 0 1 6-3.6h20A10 10 0 0 1 40 16z" fill="#e4e8ed" stroke="none"/>'
     + '<path d="M10 18h4v-4h3v4h4v3h-4v4h-3v-4h-4z" fill="%s"/>' % DARK[1]
     + '<circle cx="34" cy="17" r="2.2" fill="%s"/>' % BLUE[1]
     + '<circle cx="38.4" cy="21.4" r="2.2" fill="%s"/>' % RED[1]
     + '<circle cx="29.6" cy="21.4" r="2.2" fill="%s"/>' % GREEN[1]
     + '<circle cx="34" cy="25.8" r="2.2" fill="%s"/>' % YELLOW
     + '<path d="M21 17.5h2.6M24.6 17.5h2.6" stroke="%s" stroke-width="1.8" fill="none"/>' % DARK[1],
     '<path d="M7 6.5h10a5 5 0 0 1 0 10c-1.5 0-2.5-.8-3.5-1.8h-3c-1 1-2 1.8-3.5 1.8a5 5 0 0 1 0-10z" fill="%s"/>' % GREY[0]
     + '<path d="M5 10.5h3v-3h1.5v3h3V12h-3v3H8v-3H5z" fill="%s" stroke="none"/>' % DARK[1]
     + '<circle cx="17" cy="10" r="1.3" fill="%s" stroke="none"/><circle cx="17" cy="13.5" r="1.3" fill="%s" stroke="none"/>'
       % (BLUE[1], RED[1]))

icon("blocks", "Falling Blocks", SHADOW
     + "".join('<rect x="%g" y="%g" width="9" height="9" rx="1.4" fill="%s"/>'
               '<path d="M%g %gh6.6" stroke="%s" stroke-width="1.6" fill="none"/>'
               % (x, y, c[1], x + 1.2, y + 1.6, c[0])
               for x, y, c in ((6, 32, BLUE), (15, 32, BLUE), (24, 32, RED), (33, 32, GREEN),
                               (6, 23, BLUE), (24, 23, RED), (33, 23, GREEN), (33, 14, GREEN),
                               (15, 5, AMBER), (24, 5, AMBER), (15, 14, AMBER), (24, 14, RED))),
     "".join('<rect x="%g" y="%g" width="5" height="5" fill="%s" stroke-width="1"/>' % (x, y, c)
             for x, y, c in ((2, 17, BLUE[1]), (7, 17, BLUE[1]), (12, 17, RED[1]), (17, 17, GREEN[1]),
                             (17, 12, GREEN[1]), (7, 3, AMBER[1]), (12, 3, AMBER[1]), (7, 8, AMBER[1]))))

icon("solar", "Solar System", SHADOW
     + star4(9, 9, 2.6, YELLOW) + star4(41, 38, 2, "#fff") + star4(40, 7, 1.6, "#fff")
     + '<ellipse cx="24" cy="25" rx="21" ry="6.5" fill="none" stroke="%s" stroke-width="4.4" transform="rotate(-18 24 25)"/>' % O
     + '<ellipse cx="24" cy="25" rx="21" ry="6.5" fill="none" stroke="%s" stroke-width="2.4" transform="rotate(-18 24 25)"/>' % AMBER[0]
     + '<circle cx="24" cy="25" r="11" fill="%s"/>' % AMBER[1]
     + '<path d="M14 22c5 1 13 1 20-3" stroke="%s" stroke-width="1.6" fill="none"/>' % AMBER[2]
     + '<path d="M17 19a9 9 0 0 1 6-4.6" stroke="%s" stroke-width="1.6" fill="none"/>' % AMBER[0]
     + '<path d="M3.3 29.6a21 6.5 -18 0 0 41.4-9.2" fill="none" stroke="%s" stroke-width="4.4"/>' % O
     + '<path d="M3.3 29.6a21 6.5 -18 0 0 41.4-9.2" fill="none" stroke="%s" stroke-width="2.4"/>' % AMBER[0],
     '<ellipse cx="12" cy="12.5" rx="10.5" ry="3.2" fill="none" stroke-width="2.6" transform="rotate(-18 12 12.5)"/>'
     '<ellipse cx="12" cy="12.5" rx="10.5" ry="3.2" fill="none" stroke="%s" stroke-width="1.2" transform="rotate(-18 12 12.5)"/>'
     '<circle cx="12" cy="12.5" r="5.5" fill="%s"/>' % (AMBER[0], AMBER[1]))

icon("fractal", "GPU Fractal", SHADOW
     + '<rect x="4" y="4" width="40" height="37" rx="3.5" fill="%s"/>' % VIOLET[2]
     + '<circle cx="27" cy="22.5" r="13" fill="%s" opacity=".55" stroke="none"/>' % VIOLET[0]
     + '<circle cx="27" cy="22.5" r="10" fill="%s" opacity=".7" stroke="none"/>' % ORANGE[0]
     + '<path d="M36 22.5c0 6-5 9.5-10 9.5-4.6 0-7-2.6-8-5.6-1.4 0-3-1.2-3-3.9s1.6-3.9 3-3.9c1-3 3.4-5.6 8-5.6 5 0 10 3.5 10 9.5z" fill="#14101f"/>'
     + '<circle cx="13.5" cy="22.5" r="3" fill="#14101f"/>'
     + '<circle cx="9" cy="22.5" r="1.4" fill="#14101f" stroke="none"/>'
     + '<path d="M5 6.6A3 3 0 0 1 7.5 4.6h33A3 3 0 0 1 43 6.6z" fill="%s" stroke="none"/>' % VIOLET[1],
     '<rect x="2.5" y="3" width="19" height="18" rx="2" fill="%s"/>' % VIOLET[2]
     + '<circle cx="14" cy="12" r="5.6" fill="%s" stroke="none"/>' % ORANGE[0]
     + '<path d="M18 12c0 2.6-2.2 4-4.4 4-2 0-3-1.2-3.5-2.4-.7 0-1.4-.6-1.4-1.6s.7-1.6 1.4-1.6c.5-1.2 1.5-2.4 3.5-2.4 2.2 0 4.4 1.4 4.4 4z" fill="#14101f" stroke="none"/>')

icon("ide", "Kosmos IDE", window(BLUE, screen="#1b2230")
     + '<path d="M11 18.5h6" stroke="#ff8a9a" stroke-width="1.6" fill="none"/>'
     + '<path d="M18.5 18.5h9" stroke="#8fb0f0" stroke-width="1.6" fill="none"/>'
     + '<path d="M14 22.5h12" stroke="#8fe0a8" stroke-width="1.6" fill="none"/>'
     + '<path d="M14 26.5h7M22.5 26.5h6" stroke="#ffd88a" stroke-width="1.6" fill="none"/>'
     + '<path d="M11 30.5h10" stroke="#ff8a9a" stroke-width="1.6" fill="none"/>'
     + '<path d="M33 19.5l4.6 5.5-4.6 5.5" stroke="#fff" stroke-width="2" fill="none"/>',
     s_window(BLUE, "#1b2230") + '<path d="M7 10h5M8.5 12.5h6M7 15h4" stroke="#8fe0a8" stroke-width="1.3"/>')

icon("gallery", "Widget Gallery", window(GREY, screen="#eef1f5")
     + '<rect x="11" y="18" width="11" height="6" rx="3" fill="%s"/>' % BLUE[1]
     + '<circle cx="19" cy="21" r="2.2" fill="#fff"/>'
     + '<rect x="25" y="18" width="12" height="6" rx="1.4" fill="#fff"/>'
     + '<path d="M11 30.5h26" stroke="#9aa3af" stroke-width="2" fill="none"/>'
     + '<circle cx="22" cy="30.5" r="2.6" fill="%s"/>' % YELLOW,
     s_window(GREY, "#eef1f5") + '<rect x="6.5" y="9.5" width="6" height="3.4" rx="1.7" fill="%s" stroke-width=".8"/>' % BLUE[1]
     + '<path d="M6.5 15.8h11" stroke-width="1.2" fill="none"/>')

icon("clock", "Clock", SHADOW
     + '<circle cx="24" cy="23" r="18" fill="%s"/>' % AMBER[1]
     + '<circle cx="24" cy="23" r="14.5" fill="%s"/>' % PAPER
     + "".join('<path d="M%.2f %.2fL%.2f %.2f" stroke="%s" stroke-width="1.6" fill="none"/>'
               % (24 + 12.5 * math.sin(a), 23 - 12.5 * math.cos(a), 24 + 10.5 * math.sin(a), 23 - 10.5 * math.cos(a), O)
               for a in (i * math.pi / 6 for i in range(12)))
     + '<path d="M24 23V13.5M24 23l6.4 4" stroke="%s" stroke-width="2.4" fill="none"/>' % O
     + '<path d="M24 23l-4 7.4" stroke="%s" stroke-width="1.2" fill="none"/>' % RED[1]
     + '<circle cx="24" cy="23" r="1.6" fill="%s"/>' % RED[1]
     + '<path d="M11 14a15 15 0 0 1 8-6.5" stroke="%s" stroke-width="1.6" fill="none"/>' % AMBER[0],
     '<circle cx="12" cy="12" r="9" fill="%s"/><circle cx="12" cy="12" r="6.5" fill="%s" stroke-width="1"/>'
     '<path d="M12 12V7.5M12 12l3 2" fill="none" stroke-width="1.5"/>' % (AMBER[1], PAPER))

# Weather (`docs/weather.md`): the sun half behind a cloud, the forecast's
# commonest sky - its rays in the sun's darker tone, the cloud lit from
# the upper left like every other shape here.
CLOUD = "M14 38h20.5a8.5 8.5 0 0 0 1.2-16.9A11 11 0 0 0 14.6 23.5 7.3 7.3 0 0 0 14 38z"
icon("weather", "Weather", SHADOW
     + "".join('<path d="M%.2f %.2fL%.2f %.2f" stroke="%s" stroke-width="2.2" fill="none"/>'
               % (18 + 12 * math.cos(a), 17 + 12 * math.sin(a), 18 + 15.5 * math.cos(a),
                  17 + 15.5 * math.sin(a), AMBER[2])
               for a in (math.pi * (0.75 + k / 4.0) for k in range(5)))
     + '<circle cx="18" cy="17" r="9" fill="%s"/>' % YELLOW
     + '<path d="M12.5 14a6 6 0 0 1 5-4" stroke="#fff" stroke-width="1.6" fill="none"/>'
     + '<path d="%s" fill="%s"/>' % (CLOUD, PAPER)
     + '<path d="M16 36.2h18.5a6.6 6.6 0 0 0 6.6-6.6" stroke="%s" stroke-width="2.2" fill="none"/>' % PAPER_SHADE
     + '<path d="M19.5 22.5a8.6 8.6 0 0 1 7.5-3.6" stroke="#fff" stroke-width="1.6" fill="none"/>',
     '<circle cx="9" cy="8.5" r="5" fill="%s"/>' % YELLOW
     + '<path d="M7 19.5h10.5a4.3 4.3 0 0 0 .5-8.5A5.6 5.6 0 0 0 7.3 12 3.8 3.8 0 0 0 7 19.5z" fill="%s"/>' % PAPER)

GAUGE_ARC = "M8 33a16 16 0 1 1 32 0"
icon("sysbench", "System Benchmark", SHADOW
     + '<path d="M4 33a20 20 0 1 1 40 0v4a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2z" fill="%s"/>' % DARK[1]
     + '<path d="%s" stroke="%s" stroke-width="4" fill="none" stroke-linecap="butt"/>' % ("M8 33a16 16 0 0 1 8-13.9", GREEN[1])
     + '<path d="%s" stroke="%s" stroke-width="4" fill="none" stroke-linecap="butt"/>' % ("M16 19.1a16 16 0 0 1 16 0", YELLOW)
     + '<path d="%s" stroke="%s" stroke-width="4" fill="none" stroke-linecap="butt"/>' % ("M32 19.1a16 16 0 0 1 8 13.9", RED[1])
     + '<path d="M24 33L34 22" stroke="#fff" stroke-width="2.4" fill="none"/>'
     + '<circle cx="24" cy="33" r="3" fill="%s"/>' % GREY[0],
     '<path d="M2.5 16a9.5 9.5 0 1 1 19 0v2.5h-19z" fill="%s"/>' % DARK[1]
     + '<path d="M5 16a7 7 0 0 1 14 0" stroke="%s" stroke-width="1.6" fill="none"/>' % GREEN[1]
     + '<path d="M12 16l4.5-4.5" stroke="#fff" stroke-width="1.4" fill="none"/>')

icon("sysmon", "System Monitor", monitor(
    '<path d="M7.5 16h33M7.5 23h33M16 9v21.5M24.5 9v21.5M33 9v21.5" stroke="#1d3b2b" stroke-width=".8" fill="none"/>'
    '<path d="M8 27l5-5 4 3 5-8 5 6 4-4 4 2 5-6v15.5H8z" fill="#2fae5d" opacity=".35" stroke="none"/>'
    '<path d="M8 27l5-5 4 3 5-8 5 6 4-4 4 2 5-6" stroke="#7ee08a" stroke-width="1.6" fill="none"/>'
    '<circle cx="40" cy="15" r="1.4" fill="%s" stroke="none"/>' % YELLOW),
    '<rect x="2.5" y="3.5" width="19" height="13" rx="1.5" fill="%s"/>' % DARK[1]
    + '<rect x="4.5" y="5.5" width="15" height="9" fill="#0f241a" stroke="none"/>'
    + '<path d="M5 13l3-3 2 1.5 3-4 2.5 3 3-2.5" stroke="#7ee08a" stroke-width="1.3" fill="none"/>'
    + '<path d="M9 20.5h6M12 16.5v4" fill="none"/>')

INFO = ('<circle cx="%g" cy="%g" r="%g" fill="%s"/>'
        '<circle cx="%g" cy="%g" r="%g" fill="#fff" stroke="none"/>'
        '<rect x="%g" y="%g" width="%g" height="%g" rx="%g" fill="#fff" stroke="none"/>')


def info_badge(cx, cy, r):
    return INFO % (cx, cy, r, BLUE[1], cx, cy - r * 0.45, r * 0.16, cx - r * 0.14, cy - r * 0.18, r * 0.28, r * 0.68, r * 0.1)


icon("machine", "This Machine", SHADOW
     + '<rect x="9" y="8" width="30" height="21" rx="2" fill="%s"/>' % DARK[1]
     + '<rect x="11.5" y="10.5" width="25" height="16" rx="1" fill="#3a6ab8"/>'
     + '<path d="M12 23c4-3 8-5 13-3s8 1 11-1v7.5H12z" fill="#5f8fd8" stroke="none"/>'
     + '<path d="M4 31h40l-3 6H7z" fill="%s"/>' % GREY[0]
     + '<path d="M19 33.6h10" stroke="%s" stroke-width="1.4" fill="none"/>' % GREY[2]
     + info_badge(36, 31, 8),
     '<rect x="4" y="4" width="16" height="11" rx="1" fill="%s"/>' % DARK[1]
     + '<rect x="5.5" y="5.5" width="13" height="8" fill="#3a6ab8" stroke="none"/>'
     + '<path d="M2 16h20l-1.5 3h-17z" fill="%s"/>' % GREY[0]
     + info_badge(17.5, 15.5, 4.6))

icon("about", "About Kosmos", SHADOW
     + '<circle cx="24" cy="23" r="18" fill="%s"/>' % BLUE[2]
     + '<circle cx="24" cy="23" r="18" fill="none" stroke="none"/>'
     + '<path d="M9 15a17 17 0 0 1 10-7.6" stroke="%s" stroke-width="1.8" fill="none"/>' % BLUE[0]
     + star4(24, 23, 12, "#fff") + star4(33, 12, 3, YELLOW) + star4(14, 33, 2.2, YELLOW),
     '<circle cx="12" cy="12" r="9" fill="%s"/>' % BLUE[2] + star4(12, 12, 6.2))

icon("drives", "Drives", SHADOW
     + DRIVE.replace(SHADOW, "").replace('M6 21l5-7.5h26l5 7.5z', 'M6 23l5-5h26l5 5z').replace('y="21" width="38" height="17.5"', 'y="23" width="38" height="16"')
       .replace('M5.6 23.4A2.4 2.4 0 0 1 7.4 21.6h33.2a2.4 2.4 0 0 1 1.8 1.8z', 'M5.6 25.4A2.4 2.4 0 0 1 7.4 23.6h33.2a2.4 2.4 0 0 1 1.8 1.8z')
       .replace('y="27.5" width="18"', 'y="28.5" width="18"').replace('M9.5 34.5h12', 'M9.5 35h12')
       .replace('cy="29.2"', 'cy="30.2"').replace('cy="35.4" r=".9"', 'cy="36.2" r=".9"')
     + '<rect x="11" y="6" width="26" height="12" rx="2" fill="%s"/>' % ORANGE[1]
     + '<path d="M11.6 8.4A2 2 0 0 1 13 6.6h22a2 2 0 0 1 1.4 1.8z" fill="%s" stroke="none"/>' % ORANGE[0]
     + '<rect x="14" y="11" width="10" height="3" rx="1" fill="%s"/>' % ORANGE[2]
     + '<circle cx="32" cy="12.5" r="1.6" fill="#7ee08a"/>',
     '<rect x="3" y="12" width="18" height="8" rx="1.6" fill="#9aa3af"/>'
     '<rect x="6" y="4" width="12" height="7" rx="1.4" fill="%s"/><circle cx="17" cy="16" r="1.1" fill="#7ee08a"/>' % ORANGE[1])

icon("packages", "Packages", SHADOW
     + '<path d="M6 16l18-8 18 8v20l-18 7-18-7z" fill="%s"/>' % BROWN[1]
     + '<path d="M6 16l18 7 18-7-18-8z" fill="%s"/>' % BROWN[0]
     + '<path d="M24 23v20l18-7V16z" fill="%s"/>' % BROWN[2]
     + '<path d="M15 12l18 7.2v7l-4 1.6v-7l-18-7z" fill="#f4e3c4"/>'
     + '<path d="M36 26v9" stroke="%s" stroke-width="5" fill="none"/>' % O
     + '<path d="M36 26v9" stroke="%s" stroke-width="2.6" fill="none"/>' % SKY[1]
     + '<path d="M31 32l5 6 5-6z" fill="%s"/>' % SKY[1],
     '<path d="M3 8l9-4 9 4v10l-9 3.5L3 18z" fill="%s"/>' % BROWN[1]
     + '<path d="M3 8l9 3.5L21 8 12 4z" fill="%s"/><path d="M12 11.5V21.5" fill="none"/>' % BROWN[0])

icon("passwords", "Passwords", SHADOW
     + '<path d="M15 20v-5a9 9 0 0 1 18 0v5" stroke="%s" stroke-width="6.4" fill="none"/>' % O
     + '<path d="M15 20v-5a9 9 0 0 1 18 0v5" stroke="%s" stroke-width="3.6" fill="none"/>' % GREY[0]
     + '<rect x="9" y="19" width="30" height="22" rx="3" fill="%s"/>' % AMBER[1]
     + '<path d="M9.6 21.6A2.6 2.6 0 0 1 12 19.6h24a2.6 2.6 0 0 1 2.4 2z" fill="%s" stroke="none"/>' % AMBER[0]
     + '<circle cx="24" cy="28.5" r="3.4" fill="%s"/>' % O
     + '<path d="M22.6 30.5h2.8l.8 6h-4.4z" fill="%s"/>' % O
     + '<path d="M36 22v17" stroke="%s" stroke-width="1.6" fill="none"/>' % AMBER[2],
     '<path d="M8 10V7.5a4 4 0 0 1 8 0V10" fill="none" stroke-width="2.6"/>'
     '<rect x="5" y="10" width="14" height="11" rx="1.5" fill="%s"/>'
     '<circle cx="12" cy="14.5" r="1.6" fill="%s" stroke="none"/>' % (AMBER[1], O))

icon("bluetooth", "Bluetooth", SHADOW
     + '<path d="M24 4c10 0 14.500 6.500 14.500 20S34 44 24 44 9.500 37.500 9.500 24 14 4 24 4z" fill="%s"/>' % BLUE[1]
     + '<path d="M11 18C12 9.500 16 5.200 24 5.200S36 9.500 37 18c-6-4.500-20-4.500-26 0z" fill="%s" stroke="none"/>' % BLUE[0]
     + '<path d="M16.500 17.500L31 31 24 37V11l7 6-14.500 13.500" stroke="#fff" stroke-width="3" fill="none"/>',
     '<path d="M12 2c5.500 0 7.500 3.500 7.500 10S17.500 22 12 22 4.500 18.500 4.500 12 6.500 2 12 2z" fill="%s"/>' % BLUE[1]
     + '<path d="M8.300 8.700l7.200 6.600L12 18.500v-13l3.500 3.200-7.200 6.600" stroke="#fff" stroke-width="1.6" fill="none"/>')

icon("firewall", "Firewall", SHADOW
     + '<path d="M24 5l15 5v12c0 10-6 17-15 21C15 39 9 32 9 22V10z" fill="%s"/>' % RED[1]
     + '<path d="M24 5.6l14.4 4.8v4.4L24 10 9.6 14.8v-4.4z" fill="%s" stroke="none"/>' % RED[0]
     + '<path d="M9 19h30M10.4 28h27.2M15 36.4h18M24 10v9M16.5 19v9M31.5 19v9M24 28v8.4" stroke="%s" stroke-width="1.8" fill="none"/>' % PAPER_SHADE
     + '<path d="M24 5l15 5v12c0 10-6 17-15 21C15 39 9 32 9 22V10z" fill="none"/>',
     '<path d="M12 2.5l8 2.8v6c0 5-3 8.5-8 10.5-5-2-8-5.500-8-10.500v-6z" fill="%s"/>' % RED[1]
     + '<path d="M4.500 9.500h15M5 14.500h14M12 4v5.500M8.500 9.500v5M15.500 9.500v5M12 14.500v5" stroke="%s" stroke-width="1.2" fill="none"/>' % PAPER_SHADE)

icon("appaccess", "App Access", SHADOW
     + '<path d="M24 5l15 5v12c0 10-6 17-15 21C15 39 9 32 9 22V10z" fill="%s"/>' % BLUE[1]
     + '<path d="M24 5.6l14.4 4.8v4.4L24 10 9.6 14.8v-4.4z" fill="%s" stroke="none"/>' % BLUE[0]
     + '<rect x="14" y="18" width="20" height="11" rx="5.5" fill="#fff"/>'
     + '<circle cx="28.5" cy="23.5" r="3.7" fill="%s"/>' % AMBER[1],
     '<path d="M12 2.5l8 2.8v6c0 5-3 8.5-8 10.5-5-2-8-5.500-8-10.500v-6z" fill="%s"/>' % BLUE[1]
     + '<rect x="6.700" y="8.500" width="10.600" height="6" rx="3" fill="#fff"/>'
     + '<circle cx="14.300" cy="11.500" r="1.900" fill="%s"/>' % AMBER[1])

icon("servers", "Servers", SHADOW
     + '<path d="M10 40.5v2.5M38 40.5v2.5" stroke="%s" stroke-width="2.4"/>' % O
     + '<rect x="7" y="6" width="34" height="15.5" rx="2.2" fill="#6b5bd6"/>'
     + '<path d="M7.6 8.4A2.2 2.2 0 0 1 9.2 6.6h29.6a2.2 2.2 0 0 1 1.6 1.8z" fill="#9b8ef0" stroke="none"/>'
     + '<rect x="7" y="24" width="34" height="15.5" rx="2.2" fill="#6b5bd6"/>'
     + '<path d="M7.6 26.4A2.2 2.2 0 0 1 9.2 24.6h29.6a2.2 2.2 0 0 1 1.6 1.8z" fill="#9b8ef0" stroke="none"/>'
     + '<rect x="11" y="11.2" width="13" height="4.6" rx="1" fill="#2d2470"/>'
     + '<rect x="11" y="29.2" width="13" height="4.6" rx="1" fill="#2d2470"/>'
     + '<path d="M27 11v6M29.5 11v6M27 29v6M29.5 29v6" stroke="#4b3db0" stroke-width="1.1" fill="none"/>'
     + '<circle cx="34" cy="13.5" r="1.6" fill="#7ee08a"/>'
     + '<circle cx="37.6" cy="13.5" r="1.6" fill="%s"/>' % YELLOW
     + '<circle cx="34" cy="31.5" r="1.6" fill="#7ee08a"/>'
     + '<circle cx="37.6" cy="31.5" r="1.6" fill="#4b3db0"/>',
     '<rect x="4" y="4" width="16" height="7" rx="1.5" fill="%s"/><rect x="4" y="13" width="16" height="7" rx="1.5" fill="%s"/>'
     '<path d="M7 7.5h6M7 16.5h6" fill="none"/>'
     '<circle cx="16.5" cy="7.5" r="1.1" fill="#7ee08a"/><circle cx="16.5" cy="16.5" r="1.1" fill="#7ee08a"/>' % (VIOLET[1], VIOLET[1]))

icon("sandboxes", "Sandboxes", SHADOW
     + '<path d="M4 22l20-9 20 9v15l-20 6-20-6z" fill="%s"/>' % BROWN[2]
     + '<path d="M7 23.5l17-7.6 17 7.6-17 6.4z" fill="%s"/>' % AMBER[0]
     + '<path d="M4 22l20 8 20-8" fill="none"/>'
     + '<path d="M24 30v13" fill="none"/>'
     + '<path d="M4 22v15l20 6V30z" fill="%s"/>' % BROWN[1]
     + '<rect x="14" y="3" width="20" height="16" rx="2" fill="%s"/>' % DARK[1]
     + '<path d="M14.6 5.4A2 2 0 0 1 16 3.6h16a2 2 0 0 1 1.4 1.8z" fill="%s" stroke="none"/>' % DARK[0]
     + '<rect x="16.5" y="7" width="15" height="9.5" rx=".8" fill="#12161c"/>'
     + '<path d="M18.5 10l2 1.6-2 1.6M22 13.4h3.5" stroke="#7ee08a" stroke-width="1.2" fill="none"/>',
     '<path d="M2 11l10-4.5L22 11v7.5L12 21.5 2 18.5z" fill="%s"/>' % BROWN[1]
     + '<path d="M2 11l10 4 10-4" fill="none"/>'
     + '<rect x="7" y="2" width="10" height="8" rx="1" fill="%s"/>' % DARK[1])

icon("logview", "Log Viewer", SHADOW
     + '<rect x="8" y="5" width="32" height="37" rx="2.5" fill="#1b2027"/>'
     + '<path d="M8.6 7.6A2.4 2.4 0 0 1 10.5 5.6h27a2.4 2.4 0 0 1 1.9 2z" fill="%s" stroke="none"/>' % DARK[0]
     + "".join('<circle cx="13" cy="%g" r="1.5" fill="%s" stroke="none"/><path d="M16.5 %gh%g" stroke="#8a94a1" stroke-width="1.4" fill="none"/>'
               % (y, c, y, w) for y, c, w in ((12, "#7ee08a", 18), (17, "#7ee08a", 14), (22, YELLOW, 19),
                                              (27, "#7ee08a", 12), (32, "#ff5a4f", 17), (37, "#7ee08a", 15))),
     '<rect x="4" y="2.5" width="16" height="19" rx="1.5" fill="#1b2027"/>'
     + "".join('<circle cx="7" cy="%g" r="1" fill="%s" stroke="none"/><path d="M9.5 %gh7" stroke="#8a94a1" stroke-width="1.2"/>'
               % (y, c, y) for y, c in ((7, "#7ee08a"), (11, YELLOW), (15, "#ff5a4f"), (19, "#7ee08a"))))

icon("scheduler", "Scheduler", SHADOW
     + '<rect x="21" y="3" width="6" height="4" rx="1" fill="%s"/>' % GREY[0]
     + '<path d="M36 9l3 3" stroke="%s" stroke-width="3.6" fill="none"/>' % O
     + '<circle cx="24" cy="25" r="17" fill="%s"/>' % GREY[0]
     + '<circle cx="24" cy="25" r="13.5" fill="%s"/>' % PAPER
     + '<path d="M24 25V14.5A10.5 10.5 0 0 1 34.5 25z" fill="%s" stroke="none"/>' % SKY[0]
     + '<path d="M24 25V14.5A10.5 10.5 0 0 1 34.5 25" fill="none" stroke="%s" stroke-width="1"/>' % SKY[1]
     + '<path d="M24 25l7-7" stroke="%s" stroke-width="2.2" fill="none"/>' % RED[1]
     + '<circle cx="24" cy="25" r="1.8" fill="%s"/>' % RED[1]
     + '<path d="M11 17a15 15 0 0 1 7-6" stroke="#fff" stroke-width="1.6" fill="none"/>',
     '<circle cx="12" cy="13" r="8.5" fill="%s"/><circle cx="12" cy="13" r="6" fill="%s" stroke-width="1"/>'
     '<rect x="10.5" y="1.5" width="3" height="2.6" fill="%s" stroke-width="1"/>'
     '<path d="M12 13l3.5-3.5" stroke="%s" stroke-width="1.5"/>' % (GREY[0], PAPER, GREY[0], RED[1]))

BOOK = (SHADOW
        + '<path d="M9 6h27a3 3 0 0 1 3 3v29H12a3 3 0 0 0-3 3z" fill="%s"/>' % BLUE[1]
        + '<path d="M9 41a3 3 0 0 1 3-3h27v4H12a1 1 0 0 1-1-1z" fill="%s"/>' % PAPER
        + '<path d="M9 6v35" fill="none"/>'
        + '<path d="M13 6v32" stroke="%s" stroke-width="1.6" fill="none"/>' % BLUE[2]
        + '<path d="M15 8h21" stroke="%s" stroke-width="1.4" fill="none"/>' % BLUE[0]
        + star4(26, 21, 7, YELLOW)
        + '<path d="M20 31h12" stroke="%s" stroke-width="1.6" fill="none"/>' % YELLOW)
S_BOOK = ('<path d="M5 3h13a1.5 1.5 0 0 1 1.5 1.5V18H6.5A1.5 1.5 0 0 0 5 19.5z" fill="%s"/>' % BLUE[1]
          + '<path d="M5 19.5A1.5 1.5 0 0 1 6.5 18h13v2.5h-13a1.5 1.5 0 0 1-1.5-1z" fill="%s"/>' % PAPER
          + star4(12.5, 10.5, 3.8, YELLOW))
icon("book", "The Kosmos Book", BOOK, S_BOOK)

icon("network", "Network", SHADOW
     + '<circle cx="24" cy="22" r="17" fill="%s"/>' % SKY[1]
     + '<path d="M10 14a16 16 0 0 1 9-7" stroke="%s" stroke-width="1.6" fill="none"/>' % SKY[0]
     + '<path d="M24 12L13 29M24 12l11 17M13 29h22" stroke="#fff" stroke-width="2" fill="none"/>'
     + '<circle cx="24" cy="12" r="4" fill="%s"/>' % YELLOW
     + '<circle cx="13" cy="29" r="4" fill="#fff"/>'
     + '<circle cx="35" cy="29" r="4" fill="#fff"/>',
     '<circle cx="12" cy="12" r="9" fill="%s"/>' % SKY[1]
     + '<path d="M12 6.5L7 15.5M12 6.5l5 9M7 15.5h10" stroke="#fff" stroke-width="1.2" fill="none"/>'
     + '<circle cx="12" cy="6.5" r="2" fill="%s" stroke-width="1"/><circle cx="7" cy="15.5" r="2" fill="#fff" stroke-width="1"/>'
       '<circle cx="17" cy="15.5" r="2" fill="#fff" stroke-width="1"/>' % YELLOW)

icon("preferences", "Preferences", SHADOW
     + '<rect x="4" y="7" width="31" height="31" rx="3" fill="#8a94a1"/>'
     + '<path d="M4.6 9.6A2.6 2.6 0 0 1 7 7.6h25a2.6 2.6 0 0 1 2.4 2z" fill="#b7c0ca" stroke="none"/>'
     + '<path d="M9 15.5h21M9 22.5h21M9 29.5h21" stroke="#3a414b" stroke-width="2.4" fill="none"/>'
     + '<rect x="12" y="12.4" width="5" height="6.2" rx="1.2" fill="%s"/>' % YELLOW
     + '<rect x="22" y="19.4" width="5" height="6.2" rx="1.2" fill="%s"/>' % YELLOW
     + '<rect x="15" y="26.4" width="5" height="6.2" rx="1.2" fill="%s"/>' % YELLOW
     + '<path d="%s" fill="#c3c9d1"/>' % gear(34.5, 33.5, 7.4, 10, 9)
     + '<circle cx="34.5" cy="33.5" r="4.2" fill="#6e7883"/>'
     + '<circle cx="34.5" cy="33.5" r="1.8" fill="#c3c9d1"/>'
     + '<path d="M28 29.5a7.4 7.4 0 0 1 4-3.4" stroke="#fff" stroke-width="1.3" fill="none"/>',
     '<rect x="3" y="4" width="18" height="16" rx="2" fill="%s"/>' % GREY[1]
     + '<path d="M7 8.5h10M7 12h10M7 15.5h10" fill="none"/>'
     + '<circle cx="10" cy="8.5" r="1.6" fill="%s"/><circle cx="15" cy="12" r="1.6" fill="%s"/><circle cx="9" cy="15.5" r="1.6" fill="%s"/>'
       % (YELLOW, YELLOW, YELLOW))


def keycap(x, y, w, h, glyph):
    return ('<rect x="%g" y="%g" width="%g" height="%g" rx="3" fill="%s"/>' % (x, y, w, h, GREY[1])
            + '<rect x="%g" y="%g" width="%g" height="%g" rx="2.4" fill="%s"/>' % (x + 2, y + 1.6, w - 4, h - 5.5, "#eef1f5")
            + glyph)


icon("shortcuts", "Shortcuts", SHADOW
     + keycap(5, 18, 20, 21, '<path d="M10 25.5l5 4 5-4" stroke="%s" stroke-width="2" fill="none"/>' % O)
     + keycap(22, 6, 21, 22, star4(32.5, 15.5, 5.2, YELLOW)),
     '<rect x="2.5" y="9" width="10" height="11" rx="1.6" fill="#eef1f5"/>'
     '<rect x="11" y="3.5" width="10.5" height="11" rx="1.6" fill="#eef1f5"/>' + star4(16.2, 9, 3, YELLOW))

LAUNCH_TILES = (RED, AMBER, GREEN, BLUE, VIOLET, SKY, ORANGE, TEAL, GREY)
icon("launcher", "Launcher", SHADOW
     + '<rect x="4" y="4" width="40" height="38" rx="5" fill="%s"/>' % DARK[1]
     + '<path d="M4.8 7.6A4 4 0 0 1 9 4.6h30a4 4 0 0 1 4.2 3z" fill="%s" stroke="none"/>' % DARK[0]
     + "".join('<rect x="%g" y="%g" width="9" height="9" rx="2.2" fill="%s"/>' % (9 + c * 11.5, 9 + r * 11, t[1])
               for i, t in enumerate(LAUNCH_TILES) for r, c in [divmod(i, 3)]),
     '<rect x="2.5" y="2.5" width="19" height="19" rx="3" fill="%s"/>' % DARK[1]
     + "".join('<rect x="%g" y="%g" width="4" height="4" fill="%s" stroke="none"/>' % (5 + c * 5.5, 5 + r * 5.5, t[1])
               for i, t in enumerate(LAUNCH_TILES) for r, c in [divmod(i, 3)]))

icon("deskbar", "Deskbar", SHADOW
     + '<rect x="3" y="26" width="42" height="13" rx="4" fill="%s"/>' % DARK[1]
     + '<path d="M3.8 29.6A3.6 3.6 0 0 1 7 26.6h34a3.6 3.6 0 0 1 3.2 3z" fill="%s" stroke="none"/>' % DARK[0]
     + "".join('<rect x="%g" y="28.5" width="7.4" height="8" rx="2" fill="%s"/>' % (6.5 + i * 9, t[1])
               for i, t in enumerate((BLUE, RED, GREEN, AMBER)))
     + '<rect x="9" y="5" width="30" height="18" rx="2" fill="%s"/>' % "#cfe9fb"
     + '<path d="M9 18c6-5 11-6 16-3s9 2 14-2v8a2 2 0 0 1-2 2H11a2 2 0 0 1-2-2z" fill="#4fbf6a"/>',
     '<rect x="1.5" y="13" width="21" height="7" rx="2" fill="%s"/>' % DARK[1]
     + "".join('<rect x="%g" y="14.8" width="3.4" height="3.4" fill="%s" stroke="none"/>' % (4 + i * 4.4, t[1])
               for i, t in enumerate((BLUE, RED, GREEN, AMBER)))
     + '<rect x="5" y="3" width="14" height="8" fill="#cfe9fb"/>')

icon("desktop", "Desktop", monitor('<path d="M7.5 25c7-6 12-7 18-4s10 2 15-2v10.3a1.2 1.2 0 0 1-1.2 1.2H8.7a1.2 1.2 0 0 1-1.2-1.2z" fill="#4fbf6a" stroke="none"/>'
                                   '<circle cx="33" cy="14" r="3" fill="%s" stroke="none"/>' % YELLOW, screen="#8fc6ef"),
     '<rect x="2.5" y="3.5" width="19" height="13" rx="1.5" fill="%s"/>' % DARK[1]
     + '<rect x="4.5" y="5.5" width="15" height="9" fill="#8fc6ef" stroke="none"/>'
     + '<path d="M4.5 13c3-3 6-3.5 9-2s4.5 1 6-.5v4h-15z" fill="#4fbf6a" stroke="none"/>'
     + '<path d="M9 20.5h6M12 16.5v4" fill="none"/>')

icon("notifications", "Notifications", SHADOW
     + '<path d="M24 6a12 12 0 0 1 12 12v9l4 6H8l4-6v-9A12 12 0 0 1 24 6z" fill="%s"/>' % AMBER[1]
     + '<path d="M14 16a10 10 0 0 1 6-7.4" stroke="%s" stroke-width="1.8" fill="none"/>' % AMBER[0]
     + '<path d="M8 33h32" fill="none"/>'
     + '<path d="M19.5 34.5a4.5 4.5 0 0 0 9 0z" fill="%s"/>' % AMBER[2]
     + '<circle cx="36" cy="10" r="5.2" fill="#ff5a4f"/>',
     '<path d="M12 3a6 6 0 0 1 6 6v4.5l2 3H4l2-3V9a6 6 0 0 1 6-6z" fill="%s"/>' % AMBER[1]
     + '<path d="M10 17.5a2 2 0 0 0 4 0z" fill="%s"/><circle cx="18" cy="5" r="2.6" fill="#ff5a4f"/>' % AMBER[2])

icon("info", "Get Info", SHADOW + info_badge(24, 23, 18)
     + '<path d="M10 15a16 16 0 0 1 9-8" stroke="%s" stroke-width="1.8" fill="none"/>' % BLUE[0],
     info_badge(12, 12, 9))

icon("power", "Shut Down", SHADOW
     + '<circle cx="24" cy="23" r="18" fill="%s"/>' % RED[1]
     + '<path d="M10 15a16 16 0 0 1 9-8" stroke="%s" stroke-width="1.8" fill="none"/>' % RED[0]
     + '<path d="M17.5 15.5a10 10 0 1 0 13 0" stroke="#fff" stroke-width="3.4" fill="none"/>'
     + '<path d="M24 11v11" stroke="#fff" stroke-width="3.4" fill="none"/>',
     '<circle cx="12" cy="12" r="9" fill="%s"/>' % RED[1]
     + '<path d="M8.6 8.4a5 5 0 1 0 6.8 0M12 6.5v5" stroke="#fff" stroke-width="1.7" fill="none"/>')

icon("connect", "Connect to Server", SHADOW
     + DRIVE.replace(SHADOW, "").replace('fill="#9aa3af"', 'fill="%s"' % VIOLET[1]).replace('fill="#c3c9d1"', 'fill="%s"' % VIOLET[0])
       .replace('fill="#b8c0ca"', 'fill="%s"' % VIOLET[0])
     + '<path d="M24 13V4" stroke="%s" stroke-width="4.6" fill="none"/>' % O
     + '<path d="M24 13V4" stroke="%s" stroke-width="2.4" fill="none"/>' % YELLOW
     + '<path d="M18.5 4h11" stroke="%s" stroke-width="2.4" fill="none"/>' % O,
     S_DRIVE.replace('fill="#9aa3af"', 'fill="%s"' % VIOLET[1])
     + '<path d="M12 8V3M9.5 3h5" fill="none" stroke-width="1.6"/>')

# The dock's Kosmos button wears a rocket - Diego, 11 October 2026: "can we
# use the rocket icon for the kosmos button in the dock?" - which was
# Haiku's Launchbox until this set; this is Kosmos's own.
icon("rocket", "Kosmos", SHADOW
     + '<path d="M17 30c-5 1-8 5-9 11 6-1 10-4 11-9z" fill="%s"/>' % ORANGE[1]
     + '<path d="M15.5 32.5c-2.6.8-4 2.8-4.6 6 3-.6 5-2 5.6-4.6z" fill="%s" stroke="none"/>' % YELLOW
     + '<path d="M14 25l-6 3 2-7 7-2zM23 34l-3 6 7-2 2-7z" fill="%s"/>' % RED[1]
     + '<path d="M40 6c-9 0-17 5-23 14l-2 5 8 8 5-2c9-6 14-14 14-23 0-1-1-2-2-2z" fill="%s"/>' % PAPER
     + '<path d="M40 6c-9 0-17 5-23 14l-2 5 3 3c4-10 11-17 22-21-.2-.6-.6-1-1-1z" fill="#fff" stroke="none"/>'
     + '<path d="M33.5 6.8c2.2.8 6.6 5 7.7 7.7 .9-2.6 1.3-5.3 1.3-8.1 0-.3-.3-.7-.7-.7-2.8 0-5.6.4-8.3 1.1z" fill="%s"/>' % RED[1]
     + '<circle cx="29.5" cy="18.5" r="4" fill="%s"/>' % SKY[1]
     + '<path d="M27.6 17a2.4 2.4 0 0 1 1.8-1.4" stroke="#fff" stroke-width="1.2" fill="none"/>',
     '<path d="M8.5 15c-2.5.5-4 2.5-4.5 5.5 3-.5 5-2 5.5-4.5z" fill="%s"/>' % ORANGE[1]
     + '<path d="M20 3c-4.5 0-8.5 2.5-11.5 7l-1 2.5 4 4 2.5-1C18.5 12.5 21 8.5 21 4c0-.5-.5-1-1-1z" fill="%s"/>' % PAPER
     + '<circle cx="15" cy="9" r="2" fill="%s" stroke-width="1"/>' % SKY[1])

icon("launchfail", "Did Not Start", SHADOW
     + '<path d="M24 5L44 40H4z" fill="%s"/>' % YELLOW
     + '<path d="M24 9.5L8 37.5" stroke="#ffe79a" stroke-width="1.6" fill="none"/>'
     + '<path d="M24 16v12" stroke="%s" stroke-width="4" fill="none"/>' % O
     + '<circle cx="24" cy="33.5" r="2.4" fill="%s"/>' % O,
     '<path d="M12 2.5l10 17.5H2z" fill="%s"/><path d="M12 8.5v5.5" stroke-width="2" fill="none"/>'
     '<circle cx="12" cy="17" r="1.1" fill="%s"/>' % (YELLOW, O))

icon("loading", "Loading", SHADOW
     + '<path d="M11 4h26M11 42h26" stroke="%s" stroke-width="3.6" fill="none"/>' % O
     + '<path d="M11 4h26M11 42h26" stroke="%s" stroke-width="1.8" fill="none"/>' % BROWN[1]
     + '<path d="M14 5.5h20c0 9-7 12.5-7 17.5s7 8.5 7 17.5H14c0-9 7-12.5 7-17.5S14 14.5 14 5.5z" fill="#dff2fb"/>'
     + '<path d="M17 13h14c-1.5 3.5-5 6-6 9h-2c-1-3-4.5-5.5-6-9z" fill="%s"/>' % AMBER[1]
     + '<path d="M16.5 40c1-5 6-8 7.5-8s6.5 3 7.5 8z" fill="%s"/>' % AMBER[1],
     '<path d="M6 2.5h12M6 21.5h12" fill="none" stroke-width="1.8"/>'
     '<path d="M7.5 3.5h9c0 4.5-3 6-3 8.5s3 4 3 8.5h-9c0-4.5 3-6 3-8.5s-3-4-3-8.5z" fill="#dff2fb"/>'
     '<path d="M8.5 20c.5-2.5 3-4 3.5-4s3 1.5 3.5 4z" fill="%s" stroke="none"/>' % AMBER[1])

# Remote Terminal: the Terminal's window with its prompt, and a globe at its
# corner for the other machine it reaches (`docs/sshclient.md`).
# Chat: a speech bubble with a channel's # in it, and an answer under it
# (`docs/irc.md`).
icon("chat", "Chat", SHADOW
     + '<path d="M10 6h18a6 6 0 0 1 6 6v10a6 6 0 0 1-6 6H18l-8 7v-7a6 6 0 0 1-6-6V12a6 6 0 0 1 6-6z" fill="%s"/>' % SKY[1]
     + '<path d="M7 11a4 4 0 0 1 3-2.4" stroke="%s" stroke-width="1.6" fill="none"/>' % SKY[0]
     + '<path d="M13 10.5l-1.6 13M18.6 10.5l-1.6 13M8.6 14.6h11.2M7.8 19.4h11.2" stroke="#fff" stroke-width="2" fill="none"/>'
     + '<path d="M26 19h12a5.5 5.5 0 0 1 5.5 5.5v6a5.5 5.5 0 0 1-5.5 5.5v6l-7-6h-5a5.5 5.5 0 0 1-5.5-5.5v-6A5.5 5.5 0 0 1 26 19z" fill="%s"/>' % AMBER[1]
     + '<path d="M23 23.5a3.5 3.5 0 0 1 2.6-2" stroke="%s" stroke-width="1.4" fill="none"/>' % AMBER[0]
     + '<circle cx="26.5" cy="27.5" r="1.6" fill="%s" stroke="none"/>' % O
     + '<circle cx="32" cy="27.5" r="1.6" fill="%s" stroke="none"/>' % O
     + '<circle cx="37.5" cy="27.5" r="1.6" fill="%s" stroke="none"/>' % O,
     '<path d="M5 3h9a3 3 0 0 1 3 3v5a3 3 0 0 1-3 3H9l-4 3.5V14a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3z" fill="%s"/>' % SKY[1]
     + '<path d="M5 6.8h7M5 9.6h5" stroke="#fff" stroke-width="1.3" fill="none"/>'
     + '<path d="M13 10h6a3 3 0 0 1 3 3v3a3 3 0 0 1-3 3v3l-3.5-3H13a3 3 0 0 1-3-3v-3a3 3 0 0 1 3-3z" fill="%s"/>' % AMBER[1]
     + '<circle cx="14" cy="14.6" r=".9" fill="%s" stroke="none"/>' % O
     + '<circle cx="16.5" cy="14.6" r=".9" fill="%s" stroke="none"/>' % O
     + '<circle cx="19" cy="14.6" r=".9" fill="%s" stroke="none"/>' % O)

# Transfer: a window with two arrows, one each way (`docs/transfer.md`).
icon("transfer", "Transfer", SHADOW
     + '<rect x="5" y="12" width="38" height="28" rx="4" fill="%s"/>' % SKY[1]
     + '<path d="M14 22h18l-5-5M34 30H16l5 5" stroke="#fff" stroke-width="3" fill="none"/>',
     '<rect x="1.5" y="4" width="21" height="16" rx="2.5" fill="%s"/>' % SKY[1]
     + '<path d="M6 10h10l-3-3M18 14H8l3 3" stroke="#fff" stroke-width="1.8" fill="none"/>')

icon("remoteterm", "Remote Terminal", window(x=3, y=5, w=36, h=31)
     + lines(9.5, 17.5, (8, 13), colour="#5f6b78", w=1.4)
     + '<path d="M9.5 24.5l3.4 2.6-3.4 2.6" stroke="#7ee08a" stroke-width="1.8" fill="none"/>'
     + '<rect x="15.5" y="28.1" width="5" height="1.8" fill="#7ee08a" stroke="none"/>'
     + '<circle cx="35" cy="33" r="9.5" fill="%s"/>' % SKY[1]
     + '<path d="M28 28.5a9 9 0 0 1 5-4.5" stroke="%s" stroke-width="1.6" fill="none"/>' % SKY[0]
     + '<ellipse cx="35" cy="33" rx="4" ry="9.5" fill="none" stroke-width="1.2"/>'
     + '<path d="M25.5 33h19M27 28h16M27 38h16" fill="none" stroke-width="1.1"/>',
     s_window()
     + '<path d="M6.5 10l2.2 1.8-2.2 1.8" stroke="#7ee08a" stroke-width="1.3" fill="none"/>'
     + '<circle cx="17.5" cy="17" r="5" fill="%s" stroke-width="1"/>' % SKY[1]
     + '<path d="M12.5 17h10M17.5 12v10" fill="none" stroke-width=".9"/>')

icon("bug", "Stuck Window", SHADOW
     + '<path d="M16 15l-6-6M32 15l6-6M12 25H5M36 25h7M13 33l-6 5M35 33l6 5" stroke="%s" stroke-width="2.4" fill="none"/>' % O
     + '<ellipse cx="24" cy="27" rx="12" ry="14" fill="%s"/>' % GREEN[1]
     + '<path d="M24 14v27" fill="none"/>'
     + '<path d="M14 21a11 13 0 0 1 9-7.6" stroke="%s" stroke-width="1.8" fill="none"/>' % GREEN[0]
     + '<circle cx="24" cy="12" r="6" fill="%s"/>' % GREEN[2]
     + '<circle cx="19" cy="25" r="2" fill="%s" stroke="none"/><circle cx="29" cy="31" r="2" fill="%s" stroke="none"/>' % (GREEN[2], GREEN[2]),
     '<ellipse cx="12" cy="13.5" rx="6" ry="7" fill="%s"/><circle cx="12" cy="6" r="3" fill="%s"/>'
     '<path d="M12 7v13.5M6 13.5H2.5M18 13.5h3.5" fill="none"/>' % (GREEN[1], GREEN[2]))

# Backlog: a clipboard holding a list, two items ticked and one still open
# (`docs/backlog.md`).
TICK = '<path d="M%g %gl2 2 3.6-4" stroke="%s" stroke-width="2" fill="none"/>'
icon("backlog", "Kosmos Backlog", SHADOW
     + '<rect x="7" y="6" width="34" height="37" rx="3" fill="%s"/>' % BROWN[1]
     + '<path d="M9.5 9.5v30" stroke="%s" stroke-width="1.6" fill="none"/>' % BROWN[0]
     + '<rect x="11" y="10" width="26" height="29" rx="1" fill="%s"/>' % PAPER
     + TICK % (14, 18, GREEN[1]) + lines(22, 18, (11,), w=1.6)
     + TICK % (14, 25, GREEN[1]) + lines(22, 25, (9,), w=1.6)
     + '<circle cx="16.8" cy="32" r="2.2" fill="%s" stroke-width="1"/>' % RED[1]
     + lines(22, 32, (12,), colour="#7d8794", w=1.6)
     + '<rect x="17" y="3" width="14" height="7" rx="2" fill="%s"/>' % GREY[1]
     + '<path d="M19 5h10" stroke="%s" stroke-width="1.2" fill="none"/>' % GREY[0],
     '<rect x="3.5" y="3.5" width="17" height="18.5" rx="1.8" fill="%s"/>' % BROWN[1]
     + '<rect x="6" y="6" width="12" height="13.5" fill="%s" stroke-width="1"/>' % PAPER
     + '<path d="M7.4 10.4l1.5 1.5 2.4-3" stroke="%s" stroke-width="1.9" fill="none"/>' % GREEN[2]
     + '<circle cx="9" cy="15.6" r="1.7" fill="%s" stroke="none"/>' % RED[1]
     + '<path d="M12.8 10.6h3.2M12.8 15.6h3.2" stroke="#5f6a76" stroke-width="1.6" fill="none"/>'
     + '<rect x="8.5" y="2" width="7" height="3.5" rx="1" fill="%s"/>' % GREY[1])


# --------------------------------------------------------------------------

def svg(body, grid, stroke):
    return ('<?xml version="1.0" encoding="UTF-8"?>\n'
            '<!-- %s -->\n'
            '<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">'
            '<g stroke="%s" stroke-width="%g" stroke-linejoin="round" stroke-linecap="round">%s</g></svg>\n'
            % (OWN, grid, grid, grid, grid, O, stroke, body))


def big(name):
    return svg(ALL[name][1], 48, 1.4)


def small(name):
    return svg(ALL[name][2], 24, 1.25)


def chunk(kind, data):
    body = kind + data
    return (struct.pack(">I", len(data)) + body
            + struct.pack(">I", zlib.crc32(body) & 0xffffffff))


def sign(png):
    """The PNG with a tEXt chunk naming its author put after IHDR."""
    assert png[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
    ihdr_end = 8 + 8 + struct.unpack(">I", png[8:12])[0] + 4
    assert png[12:16] == b"IHDR"
    return png[:ihdr_end] + chunk(b"tEXt", b"Copyright\x00" + OWN.encode()) + png[ihdr_end:]


def render(path, size, work):
    page_ = os.path.join(work, "icon-%d.html" % size)
    shot = os.path.join(work, "icon-%d.png" % size)
    with open(page_, "w") as f:
        f.write('<!doctype html><style>html,body{margin:0;background:transparent}'
                'img{display:block;width:%dpx;height:%dpx}</style><img src="file://%s">' % (size, size, path))
    if os.path.exists(shot):
        os.remove(shot)
    subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars",
                    "--force-device-scale-factor=1", "--default-background-color=00000000",
                    "--window-size=%d,%d" % (size, size), "--screenshot=" + shot, "file://" + page_],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
    with open(shot, "rb") as f:
        png = f.read()
    width, height, depth, colour = struct.unpack(">IIBB", png[16:26])
    assert (width, height, depth, colour) == (size, size, 8, 6), \
        "%s at %d came back %dx%d, depth %d, colour %d" % (path, size, width, height, depth, colour)
    return sign(png)


def write_sheet():
    """docs/icons.html: every icon at 64, 32 and 16, as the system draws them."""
    def cell(name):
        title = ALL[name][0]
        b = big(name).split("\n", 2)[2]
        s = small(name).split("\n", 2)[2]
        return ('<figure><div class="sizes">%s%s%s</div><figcaption>%s<code>%s</code></figcaption></figure>'
                % (b.replace('width="48" height="48"', 'width="64" height="64"'),
                   b.replace('width="48" height="48"', 'width="32" height="32"'),
                   s.replace('width="24" height="24"', 'width="16" height="16"'), title, name))
    cells = "\n".join(cell(n) for n in ALL)
    with open(SHEET, "w") as f:
        f.write("""<!-- %s -->
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<!-- Written by tools/icons.py from its drawings: every Kosmos icon at 64 and
     32 from its detailed drawing and at 16 from its simple one. Do not edit
     by hand; change the drawing and run the tool. -->
<title>Kosmos icons</title>
<style>
  :root { --ground: #f3f4f7; --ink: #1b2330; --muted: #5b6677; --cell: #fff; --rule: #dde2ea; color-scheme: light; }
  @media (prefers-color-scheme: dark) { :root:not([data-theme="light"]) { --ground: #15181d; --ink: #e7eaf0; --muted: #a0a8b6; --cell: #1f2228; --rule: #2c323b; color-scheme: dark; } }
  :root[data-theme="dark"] { --ground: #15181d; --ink: #e7eaf0; --muted: #a0a8b6; --cell: #1f2228; --rule: #2c323b; color-scheme: dark; }
  body { margin: 0; background: var(--ground); color: var(--ink); font: 14px/1.5 system-ui, sans-serif; }
  main { max-width: 1180px; margin: 0 auto; padding: 28px 16px 56px; }
  h1 { font-size: 26px; margin: 0 0 4px; }
  p { color: var(--muted); max-width: 70ch; margin: 0 0 18px; }
  .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); gap: 10px; }
  figure { margin: 0; background: var(--cell); border: 1px solid var(--rule); border-radius: 10px; padding: 12px 10px 10px; }
  .sizes { display: flex; align-items: flex-end; justify-content: center; gap: 10px; min-height: 66px; }
  figcaption { text-align: center; margin-top: 8px; font-size: 12px; }
  code { display: block; color: var(--muted); font-size: 11px; }
  .desk { background: #3d63b8; border-radius: 10px; padding: 14px; margin: 0 0 18px; display: flex; flex-wrap: wrap; gap: 12px; }
</style>
</head>
<body>
<main>
<h1>Kosmos icons</h1>
<p>%d icons in Enamel, the style chosen on 1 December 2026. Each at 64 and 32
pixels from its detailed drawing and at 16 from its simple one. The
drawings are in <code style="display:inline">tools/icons.py</code>; the SVGs and PNGs it writes are in
<code style="display:inline">assets/icons/</code>.</p>
<div class="desk">%s</div>
<div class="grid">
%s
</div>
</main>
</body>
</html>
""" % (OWN, len(ALL), "".join(big(n).split("\n", 2)[2] for n in ALL), cells))
    print("docs/icons.html: %d icons" % len(ALL))


def main():
    args = sys.argv[1:]
    write_sheet()
    if args == ["--sheet"]:
        return
    names = [n for n in ALL if not args or n in args]
    os.makedirs(DRAWN, exist_ok=True)
    work = scratch.directory("icons")
    for name in names:
        paths = {}
        for which, text in (("", big(name)), ("-16", small(name))):
            p = os.path.join(DRAWN, name + which + ".svg")
            with open(p, "w") as f:
                f.write(text)
            paths[which] = p
        for size, folder_, source in ((16, "16x16", paths["-16"]), (32, "", paths[""]), (64, "64x64", paths[""])):
            out = os.path.join(ICONS, folder_, name + ".png")
            data = render(source, size, work)
            with open(out, "wb") as f:
                f.write(data)
        print("%-14s 16 32 64" % name)


if __name__ == "__main__":
    main()
