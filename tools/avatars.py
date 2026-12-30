#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The pictures a person chooses for themselves (`docs/login.md` D17).

Ten round pictures written as SVG, from shapes anybody can read and change:
a planet with a ring, the Moon, a rocket, a comet, a galaxy, the Sun, the
Earth, an astronaut, mountains at night and a cat. The first-password sheet
offers them in a row, and the lock shows the one chosen above its fields;
the keyring keeps its name in the person's record (`peopleproto.h`,
`picture`). The desktop draws each at the size it shows.

Usage: avatars.py OUTDIR
"""

import math
import os
import sys

NAMES = ["planet", "moon", "rocket", "comet", "galaxy",
         "sun", "earth", "astronaut", "mountains", "cat"]

HEAD = "<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->\n"


# ---------------------------------------------------------------------
# Shapes, in a square from 0 to 1, each an element without its colour.
# `CLIPS` holds what a drawing's shapes are cut by.
# ---------------------------------------------------------------------

CLIPS = []


def n(v):
    """A length in the drawing, which is 100 wide."""
    return ("%.3f" % (v * 100)).rstrip("0").rstrip(".")


def circle(cx, cy, r):
    return '<circle cx="%s" cy="%s" r="%s"' % (n(cx), n(cy), n(r))


def ellipse(cx, cy, rx, ry, turn=0.0):
    turned = ' transform="rotate(%.3f %s %s)"' % (math.degrees(turn), n(cx), n(cy)) if turn else ""
    return '<ellipse cx="%s" cy="%s" rx="%s" ry="%s"%s' % (n(cx), n(cy), n(rx), n(ry), turned)


def polygon(points):
    return '<polygon points="%s"' % " ".join("%s,%s" % (n(x), n(y)) for x, y in points)


def ring(cx, cy, outer, inner, turn, near=False):
    """An ellipse with another cut from its middle, or its near half."""
    def half(rx, ry, back):
        ends = (cx + rx, cx - rx) if not back else (cx - rx, cx + rx)
        return "%s %s A%s %s 0 0 %d %s %s" % (n(ends[0]), n(cy), n(rx), n(ry), 0 if back else 1,
                                              n(ends[1]), n(cy))

    d = "M%sL%sZ" % (half(*outer, False), half(*inner, True))

    if not near:
        d += "M%s %sA%s %s 0 0 1 %s %sL%s %sA%s %s 0 0 0 %s %sZ" % (
            n(cx - outer[0]), n(cy), n(outer[0]), n(outer[1]), n(cx + outer[0]), n(cy),
            n(cx + inner[0]), n(cy), n(inner[0]), n(inner[1]), n(cx - inner[0]), n(cy))

    return '<path d="%s" transform="rotate(%.3f %s %s)"' % (d, math.degrees(turn), n(cx), n(cy))


def crescent(ax, ay, ar, bx, by, br):
    """What is left of circle a with circle b taken away, where they cross."""
    d = math.hypot(bx - ax, by - ay)
    along = (ar * ar - br * br + d * d) / (2 * d)
    off = math.sqrt(ar * ar - along * along)
    ux, uy = (bx - ax) / d, (by - ay) / d
    px, py = ax + ux * along, ay + uy * along
    one, two = (px - uy * off, py + ux * off), (px + uy * off, py - ux * off)

    return '<path d="M%s %sA%s %s 0 %d 1 %s %sA%s %s 0 %d 0 %s %sZ"' % (
        n(one[0]), n(one[1]), n(ar), n(ar), 1 if along > 0 else 0, n(two[0]), n(two[1]),
        n(br), n(br), 1 if along > d else 0, n(one[0]), n(one[1]))


def both(shape, cut):
    """A shape, only where another is."""
    CLIPS.append(cut + "/>")
    return '<g clip-path="url(#c%d)">%s' % (len(CLIPS), shape)


def bar(x0, y0, x1, y1, w):
    """A stroke from one point to another, `w` wide."""
    dx, dy = x1 - x0, y1 - y0
    length = math.hypot(dx, dy)
    ox, oy = -dy / length * w / 2, dx / length * w / 2
    return polygon([(x0 + ox, y0 + oy), (x1 + ox, y1 + oy), (x1 - ox, y1 - oy), (x0 - ox, y0 - oy)])


def stars(seed, count, r=0.008):
    out, s = [], seed
    for _ in range(count):
        s = (s * 1103515245 + 12345) & 0x7fffffff
        x = (s % 1000) / 1000
        s = (s * 1103515245 + 12345) & 0x7fffffff
        y = (s % 1000) / 1000
        out.append((circle(x, y, r * (0.6 + (s % 7) / 7)), 0xffffff, 200))
    return out


# ---------------------------------------------------------------------
# The ten.
# ---------------------------------------------------------------------

def planet():
    body = circle(0.5, 0.5, 0.22)
    whole = ring(0.5, 0.52, (0.40, 0.11), (0.30, 0.065), -0.35)
    # The ring's near half is in front of the planet, its far half behind.
    near = ring(0.5, 0.52, (0.40, 0.11), (0.30, 0.065), -0.35, near=True)
    band = both(body, ellipse(0.5, 0.47, 0.30, 0.035, -0.35))
    return (0x1d2b64, 0x3a1c71), stars(7, 18) + [
        (whole, 0xf6d365),
        (body, 0xf39c4a),
        (band, 0xd9773b),
        (both(body, circle(0.43, 0.42, 0.10)), 0xffc27a, 120),
        (near, 0xf6d365),
    ]


def moon():
    lit = crescent(0.48, 0.5, 0.26, 0.60, 0.42, 0.23)
    return (0x141e30, 0x35577d), stars(11, 22) + [
        (lit, 0xfdf3c7),
        (circle(0.36, 0.60, 0.035), 0xe8d9a0),
        (circle(0.33, 0.45, 0.025), 0xe8d9a0),
    ]


def rocket():
    body = ellipse(0.5, 0.45, 0.11, 0.27)
    nose = both(body, polygon([(0, 0), (1, 0), (1, 0.30), (0, 0.30)]))
    return (0x0f9b8e, 0x16384a), stars(3, 10) + [
        (polygon([(0.44, 0.66), (0.56, 0.66), (0.5, 0.88)]), 0xffb347),
        (polygon([(0.47, 0.66), (0.53, 0.66), (0.5, 0.80)]), 0xfff1a8),
        (polygon([(0.39, 0.52), (0.30, 0.72), (0.42, 0.66)]), 0xe74c3c),
        (polygon([(0.61, 0.52), (0.70, 0.72), (0.58, 0.66)]), 0xe74c3c),
        (body, 0xf4f6f8),
        (nose, 0xe74c3c),
        (circle(0.5, 0.44, 0.055), 0x2c3e50),
        (circle(0.5, 0.44, 0.038), 0x5dade2),
    ]


def comet():
    tail = polygon([(0.66, 0.34), (0.16, 0.86), (0.08, 0.74), (0.60, 0.28)])
    inner = polygon([(0.64, 0.33), (0.22, 0.80), (0.16, 0.74), (0.61, 0.30)])
    return (0x2b1055, 0x7597de), stars(19, 20) + [
        (tail, 0xa9c9ff, 150),
        (inner, 0xe3eeff, 200),
        (circle(0.66, 0.31, 0.10), 0xffffff, 90),
        (circle(0.66, 0.31, 0.065), 0xffffff),
    ]


def galaxy():
    shapes = stars(23, 14, 0.006)
    for arm in (0, math.pi):
        for i in range(46):
            t = i / 45
            a = arm + t * 3.4 * math.pi / 2 + 0.3
            r = 0.04 + t * 0.30
            x, y = 0.5 + r * math.cos(a), 0.5 + r * math.sin(a) * 0.72
            shapes.append((circle(x, y, 0.030 * (1 - t) + 0.008), 0xd6c7ff if i % 3 else 0xffffff, 170))
    shapes.append((ellipse(0.5, 0.5, 0.10, 0.075), 0xffe9c4, 180))
    shapes.append((ellipse(0.5, 0.5, 0.05, 0.04), 0xffffff))
    return (0x0b0b1e, 0x3b1f5c), shapes


def sun():
    shapes = []
    for i in range(12):
        a = i * math.pi / 6
        c, s = math.cos(a), math.sin(a)
        tip = (0.5 + c * 0.40, 0.5 + s * 0.40)
        l = (0.5 + math.cos(a - 0.16) * 0.25, 0.5 + math.sin(a - 0.16) * 0.25)
        r = (0.5 + math.cos(a + 0.16) * 0.25, 0.5 + math.sin(a + 0.16) * 0.25)
        shapes.append((polygon([tip, l, r]), 0xffd166))
    shapes.append((circle(0.5, 0.5, 0.25), 0xffb703))
    shapes.append((circle(0.5, 0.5, 0.21), 0xffd23f))
    shapes.append((circle(0.44, 0.44, 0.08), 0xffffff, 70))
    return (0xffe29f, 0xff7a59), shapes


def earth():
    globe = circle(0.5, 0.5, 0.30)
    land = [ellipse(0.40, 0.40, 0.12, 0.08, 0.5), ellipse(0.36, 0.55, 0.06, 0.12, 0.3),
            ellipse(0.62, 0.48, 0.10, 0.14, -0.4), ellipse(0.66, 0.68, 0.07, 0.05, 0.2)]
    shapes = stars(31, 16) + [(circle(0.5, 0.5, 0.32), 0x7fc8ff, 90), (globe, 0x2f80ed)]
    for piece in land:
        shapes.append((both(globe, piece), 0x3cb371))
    shapes.append((both(globe, ellipse(0.5, 0.215, 0.11, 0.035)), 0xf4f9ff))
    shapes.append((crescent(0.5, 0.5, 0.30, 0.45, 0.45, 0.30), 0x0b1d3a, 110))
    return (0x0f2027, 0x2c5364), shapes


def astronaut():
    helmet = circle(0.5, 0.48, 0.28)
    visor = ellipse(0.5, 0.50, 0.20, 0.15)
    return (0x4b6cb7, 0x182848), stars(41, 14) + [
        (polygon([(0.24, 0.98), (0.30, 0.74), (0.70, 0.74), (0.76, 0.98)]), 0xe6e9ef),
        (helmet, 0xf4f6f8),
        (both(helmet, polygon([(0, 0.66), (1, 0.66), (1, 1), (0, 1)])), 0xcfd6e0),
        (visor, 0x1b2a4a),
        (both(visor, ellipse(0.43, 0.44, 0.07, 0.035, -0.5)), 0x9fd3ff, 200),
        (both(visor, circle(0.60, 0.57, 0.02)), 0xffd6a5, 220),
    ]


def mountains():
    back = polygon([(0.0, 0.78), (0.22, 0.48), (0.38, 0.66), (0.58, 0.40), (0.82, 0.70), (1.0, 0.55), (1.0, 1.0), (0.0, 1.0)])
    front = polygon([(0.0, 0.88), (0.30, 0.60), (0.52, 0.86), (0.72, 0.66), (1.0, 0.92), (1.0, 1.0), (0.0, 1.0)])
    snow = [polygon([(0.58, 0.40), (0.52, 0.47), (0.56, 0.46), (0.59, 0.49), (0.62, 0.45), (0.65, 0.46)]),
            polygon([(0.22, 0.48), (0.17, 0.55), (0.21, 0.54), (0.24, 0.57), (0.27, 0.53)]),
            polygon([(0.30, 0.60), (0.25, 0.65), (0.29, 0.64), (0.32, 0.67), (0.35, 0.64)])]
    return (0x0f0c29, 0x5c4b8a), stars(53, 20) + [
        (circle(0.72, 0.26, 0.08), 0xfdf3c7),
        (back, 0x433a6b),
        *[(s, 0xe8e6f5) for s in snow[:2]],
        (front, 0x2a2350),
        (snow[2], 0xd9d6ee),
    ]


def cat():
    head = ellipse(0.5, 0.56, 0.27, 0.23)
    shapes = [
        (polygon([(0.26, 0.48), (0.30, 0.20), (0.46, 0.38)]), 0xf0a04b),
        (polygon([(0.74, 0.48), (0.70, 0.20), (0.54, 0.38)]), 0xf0a04b),
        (polygon([(0.30, 0.44), (0.32, 0.27), (0.42, 0.38)]), 0xffc9c9),
        (polygon([(0.70, 0.44), (0.68, 0.27), (0.58, 0.38)]), 0xffc9c9),
        (head, 0xf0a04b),
        (both(head, ellipse(0.5, 0.68, 0.16, 0.11)), 0xfff1e0),
        (ellipse(0.40, 0.54, 0.045, 0.055), 0x2d3436),
        (ellipse(0.60, 0.54, 0.045, 0.055), 0x2d3436),
        (circle(0.41, 0.53, 0.014), 0xffffff),
        (circle(0.61, 0.53, 0.014), 0xffffff),
        (polygon([(0.47, 0.63), (0.53, 0.63), (0.5, 0.67)]), 0xe17055),
    ]
    for side in (-1, 1):
        for dy in (-0.02, 0.025):
            x0 = 0.5 + side * 0.10
            shapes.append((bar(x0, 0.67 + dy * 0.3, 0.5 + side * 0.34, 0.65 + dy, 0.008), 0x6b4a2b, 200))
    return (0xffd3e0, 0xfbc2a4), shapes


SCENES = {"planet": planet, "moon": moon, "rocket": rocket, "comet": comet, "galaxy": galaxy,
          "sun": sun, "earth": earth, "astronaut": astronaut, "mountains": mountains, "cat": cat}


def drawing(name):
    """A picture's SVG: its ground, two colours from the top left to the
    bottom right, its shapes over it, and the circle it is cut to."""
    CLIPS.clear()
    (top, bottom), shapes = SCENES[name]()
    out = []

    for shape in shapes:
        element, colour, alpha = shape if len(shape) == 3 else (*shape, 255)
        seen = ' fill-opacity="%.3f"' % (alpha / 255) if alpha < 255 else ""
        out.append('%s fill="#%06x"%s/>%s\n' % (element, colour, seen, "</g>" if element.startswith("<g") else ""))

    clips = "".join('<clipPath id="c%d">%s</clipPath>\n' % (i + 1, c) for i, c in enumerate(CLIPS))

    return (HEAD + '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">\n<defs>\n'
            '<linearGradient id="ground" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="42.094" y2="120.267">'
            '<stop offset="0" stop-color="#%06x"/><stop offset="1" stop-color="#%06x"/></linearGradient>\n'
            '<clipPath id="round"><circle cx="50" cy="50" r="50"/></clipPath>\n%s</defs>\n'
            '<circle cx="50" cy="50" r="50" fill="url(#ground)"/>\n<g clip-path="url(#round)">\n%s</g>\n</svg>\n'
            % (top, bottom, clips, "".join(out)))


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        return 2

    os.makedirs(sys.argv[1], exist_ok=True)

    for name in NAMES:
        with open(os.path.join(sys.argv[1], name + ".svg"), "w") as f:
            f.write(drawing(name))

    print("avatars: %d drawings in %s" % (len(NAMES), sys.argv[1]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
