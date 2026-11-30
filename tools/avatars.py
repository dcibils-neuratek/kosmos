#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The pictures a person chooses for themselves (`docs/login.md` D17).

Ten round pictures, drawn here from shapes rather than kept as files, so
what is in the image is something anybody can read and change: a planet
with a ring, the Moon, a rocket, a comet, a galaxy, the Sun, the Earth, an
astronaut, mountains at night and a cat. The first-password sheet offers
them in a row, and the lock shows the one chosen above its fields; the
keyring keeps its name in the person's record (`peopleproto.h`, `picture`).

Each is written at every size the desktop draws it, so nothing is scaled
when it is shown: `avatars/<name>-<size>.png`, RGBA, transparent outside
the circle. Shapes are sampled four times a pixel each way, which is what
makes the edges smooth; it takes a few seconds, once a build.

Usage: avatars.py OUTDIR [SIZE ...]       (sizes default to 48 and 112)
"""

import math
import os
import struct
import sys
import zlib

NAMES = ["planet", "moon", "rocket", "comet", "galaxy",
         "sun", "earth", "astronaut", "mountains", "cat"]

SS = 4                      # samples a pixel, each way


def hexc(h, a=255):
    return ((h >> 16) & 255, (h >> 8) & 255, h & 255, a)


# ---------------------------------------------------------------------
# Shapes, in a square from 0 to 1. Each answers whether a point is inside.
# ---------------------------------------------------------------------

def circle(cx, cy, r):
    r2 = r * r
    return lambda x, y: (x - cx) ** 2 + (y - cy) ** 2 <= r2


def ellipse(cx, cy, rx, ry, turn=0.0):
    c, s = math.cos(turn), math.sin(turn)

    def inside(x, y):
        dx, dy = x - cx, y - cy
        u, v = dx * c + dy * s, -dx * s + dy * c
        return (u / rx) ** 2 + (v / ry) ** 2 <= 1.0
    return inside


def polygon(pts):
    n = len(pts)

    def inside(x, y):
        hit = False
        j = n - 1
        for i in range(n):
            xi, yi = pts[i]
            xj, yj = pts[j]
            if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi:
                hit = not hit
            j = i
        return hit
    return inside


def both(a, b):
    return lambda x, y: a(x, y) and b(x, y)


def minus(a, b):
    return lambda x, y: a(x, y) and not b(x, y)


def where(test):
    return test


def bar(x0, y0, x1, y1, w):
    """A stroke from one point to another, `w` wide."""
    dx, dy = x1 - x0, y1 - y0
    n = math.hypot(dx, dy)
    ox, oy = -dy / n * w / 2, dx / n * w / 2
    return polygon([(x0 + ox, y0 + oy), (x1 + ox, y1 + oy), (x1 - ox, y1 - oy), (x0 - ox, y0 - oy)])


# A background: two colours from the top left to the bottom right.
def ground(top, bottom):
    a, b = hexc(top), hexc(bottom)

    def colour(x, y):
        t = min(1.0, max(0.0, (x * 0.35 + y) / 1.35))
        return tuple(a[i] + (b[i] - a[i]) * t for i in range(3))
    return colour


def stars(seed, count, r=0.008):
    out, s = [], seed
    for _ in range(count):
        s = (s * 1103515245 + 12345) & 0x7fffffff
        x = (s % 1000) / 1000
        s = (s * 1103515245 + 12345) & 0x7fffffff
        y = (s % 1000) / 1000
        out.append((circle(x, y, r * (0.6 + (s % 7) / 7)), hexc(0xffffff, 200)))
    return out


# ---------------------------------------------------------------------
# The ten.
# ---------------------------------------------------------------------

def planet():
    body = circle(0.5, 0.5, 0.22)
    ring = minus(ellipse(0.5, 0.52, 0.40, 0.11, -0.35), ellipse(0.5, 0.52, 0.30, 0.065, -0.35))
    # The ring's near half is in front of the planet, its far half behind.
    near = both(ring, lambda x, y: (y - 0.52) * math.cos(-0.35) - (x - 0.5) * math.sin(-0.35) > 0)
    band = both(body, ellipse(0.5, 0.47, 0.30, 0.035, -0.35))
    return ground(0x1d2b64, 0x3a1c71), stars(7, 18) + [
        (ring, hexc(0xf6d365)),
        (body, hexc(0xf39c4a)),
        (band, hexc(0xd9773b)),
        (both(body, circle(0.43, 0.42, 0.10)), hexc(0xffc27a, 120)),
        (near, hexc(0xf6d365)),
    ]


def moon():
    crescent = minus(circle(0.48, 0.5, 0.26), circle(0.60, 0.42, 0.23))
    return ground(0x141e30, 0x35577d), stars(11, 22) + [
        (crescent, hexc(0xfdf3c7)),
        (both(crescent, circle(0.36, 0.60, 0.035)), hexc(0xe8d9a0)),
        (both(crescent, circle(0.33, 0.45, 0.025)), hexc(0xe8d9a0)),
    ]


def rocket():
    body = ellipse(0.5, 0.45, 0.11, 0.27)
    nose = both(body, lambda x, y: y < 0.30)
    return ground(0x0f9b8e, 0x16384a), stars(3, 10) + [
        (polygon([(0.44, 0.66), (0.56, 0.66), (0.5, 0.88)]), hexc(0xffb347)),
        (polygon([(0.47, 0.66), (0.53, 0.66), (0.5, 0.80)]), hexc(0xfff1a8)),
        (polygon([(0.39, 0.52), (0.30, 0.72), (0.42, 0.66)]), hexc(0xe74c3c)),
        (polygon([(0.61, 0.52), (0.70, 0.72), (0.58, 0.66)]), hexc(0xe74c3c)),
        (body, hexc(0xf4f6f8)),
        (nose, hexc(0xe74c3c)),
        (circle(0.5, 0.44, 0.055), hexc(0x2c3e50)),
        (circle(0.5, 0.44, 0.038), hexc(0x5dade2)),
    ]


def comet():
    tail = polygon([(0.66, 0.34), (0.16, 0.86), (0.08, 0.74), (0.60, 0.28)])
    inner = polygon([(0.64, 0.33), (0.22, 0.80), (0.16, 0.74), (0.61, 0.30)])
    return ground(0x2b1055, 0x7597de), stars(19, 20) + [
        (tail, hexc(0xa9c9ff, 150)),
        (inner, hexc(0xe3eeff, 200)),
        (circle(0.66, 0.31, 0.10), hexc(0xffffff, 90)),
        (circle(0.66, 0.31, 0.065), hexc(0xffffff)),
    ]


def galaxy():
    shapes = stars(23, 14, 0.006)
    for arm in (0, math.pi):
        for i in range(46):
            t = i / 45
            a = arm + t * 3.4 * math.pi / 2 + 0.3
            r = 0.04 + t * 0.30
            x, y = 0.5 + r * math.cos(a), 0.5 + r * math.sin(a) * 0.72
            shapes.append((circle(x, y, 0.030 * (1 - t) + 0.008), hexc(0xd6c7ff if i % 3 else 0xffffff, 170)))
    shapes.append((ellipse(0.5, 0.5, 0.10, 0.075), hexc(0xffe9c4, 180)))
    shapes.append((ellipse(0.5, 0.5, 0.05, 0.04), hexc(0xffffff)))
    return ground(0x0b0b1e, 0x3b1f5c), shapes


def sun():
    shapes = []
    for i in range(12):
        a = i * math.pi / 6
        c, s = math.cos(a), math.sin(a)
        tip = (0.5 + c * 0.40, 0.5 + s * 0.40)
        l = (0.5 + math.cos(a - 0.16) * 0.25, 0.5 + math.sin(a - 0.16) * 0.25)
        r = (0.5 + math.cos(a + 0.16) * 0.25, 0.5 + math.sin(a + 0.16) * 0.25)
        shapes.append((polygon([tip, l, r]), hexc(0xffd166)))
    shapes.append((circle(0.5, 0.5, 0.25), hexc(0xffb703)))
    shapes.append((circle(0.5, 0.5, 0.21), hexc(0xffd23f)))
    shapes.append((circle(0.44, 0.44, 0.08), hexc(0xffffff, 70)))
    return ground(0xffe29f, 0xff7a59), shapes


def earth():
    globe = circle(0.5, 0.5, 0.30)
    land = [ellipse(0.40, 0.40, 0.12, 0.08, 0.5), ellipse(0.36, 0.55, 0.06, 0.12, 0.3),
            ellipse(0.62, 0.48, 0.10, 0.14, -0.4), ellipse(0.66, 0.68, 0.07, 0.05, 0.2)]
    shapes = stars(31, 16) + [(circle(0.5, 0.5, 0.32), hexc(0x7fc8ff, 90)), (globe, hexc(0x2f80ed))]
    for piece in land:
        shapes.append((both(globe, piece), hexc(0x3cb371)))
    shapes.append((both(globe, ellipse(0.5, 0.215, 0.11, 0.035)), hexc(0xf4f9ff)))
    shapes.append((both(globe, minus(circle(0.5, 0.5, 0.30), circle(0.45, 0.45, 0.30))), hexc(0x0b1d3a, 110)))
    return ground(0x0f2027, 0x2c5364), shapes


def astronaut():
    helmet = circle(0.5, 0.48, 0.28)
    visor = ellipse(0.5, 0.50, 0.20, 0.15)
    return ground(0x4b6cb7, 0x182848), stars(41, 14) + [
        (polygon([(0.24, 0.98), (0.30, 0.74), (0.70, 0.74), (0.76, 0.98)]), hexc(0xe6e9ef)),
        (helmet, hexc(0xf4f6f8)),
        (both(helmet, lambda x, y: y > 0.66), hexc(0xcfd6e0)),
        (visor, hexc(0x1b2a4a)),
        (both(visor, ellipse(0.43, 0.44, 0.07, 0.035, -0.5)), hexc(0x9fd3ff, 200)),
        (both(visor, circle(0.60, 0.57, 0.02)), hexc(0xffd6a5, 220)),
    ]


def mountains():
    back = polygon([(0.0, 0.78), (0.22, 0.48), (0.38, 0.66), (0.58, 0.40), (0.82, 0.70), (1.0, 0.55), (1.0, 1.0), (0.0, 1.0)])
    front = polygon([(0.0, 0.88), (0.30, 0.60), (0.52, 0.86), (0.72, 0.66), (1.0, 0.92), (1.0, 1.0), (0.0, 1.0)])
    snow = [polygon([(0.58, 0.40), (0.52, 0.47), (0.56, 0.46), (0.59, 0.49), (0.62, 0.45), (0.65, 0.46)]),
            polygon([(0.22, 0.48), (0.17, 0.55), (0.21, 0.54), (0.24, 0.57), (0.27, 0.53)]),
            polygon([(0.30, 0.60), (0.25, 0.65), (0.29, 0.64), (0.32, 0.67), (0.35, 0.64)])]
    return ground(0x0f0c29, 0x5c4b8a), stars(53, 20) + [
        (circle(0.72, 0.26, 0.08), hexc(0xfdf3c7)),
        (back, hexc(0x433a6b)),
        *[(s, hexc(0xe8e6f5)) for s in snow[:2]],
        (front, hexc(0x2a2350)),
        (snow[2], hexc(0xd9d6ee)),
    ]


def cat():
    head = ellipse(0.5, 0.56, 0.27, 0.23)
    shapes = [
        (polygon([(0.26, 0.48), (0.30, 0.20), (0.46, 0.38)]), hexc(0xf0a04b)),
        (polygon([(0.74, 0.48), (0.70, 0.20), (0.54, 0.38)]), hexc(0xf0a04b)),
        (polygon([(0.30, 0.44), (0.32, 0.27), (0.42, 0.38)]), hexc(0xffc9c9)),
        (polygon([(0.70, 0.44), (0.68, 0.27), (0.58, 0.38)]), hexc(0xffc9c9)),
        (head, hexc(0xf0a04b)),
        (both(head, ellipse(0.5, 0.68, 0.16, 0.11)), hexc(0xfff1e0)),
        (ellipse(0.40, 0.54, 0.045, 0.055), hexc(0x2d3436)),
        (ellipse(0.60, 0.54, 0.045, 0.055), hexc(0x2d3436)),
        (circle(0.41, 0.53, 0.014), hexc(0xffffff)),
        (circle(0.61, 0.53, 0.014), hexc(0xffffff)),
        (polygon([(0.47, 0.63), (0.53, 0.63), (0.5, 0.67)]), hexc(0xe17055)),
    ]
    for side in (-1, 1):
        for dy in (-0.02, 0.025):
            x0 = 0.5 + side * 0.10
            shapes.append((bar(x0, 0.67 + dy * 0.3, 0.5 + side * 0.34, 0.65 + dy, 0.008), hexc(0x6b4a2b, 200)))
    return ground(0xffd3e0, 0xfbc2a4), shapes


SCENES = {"planet": planet, "moon": moon, "rocket": rocket, "comet": comet, "galaxy": galaxy,
          "sun": sun, "earth": earth, "astronaut": astronaut, "mountains": mountains, "cat": cat}


# ---------------------------------------------------------------------
# Drawing and writing.
# ---------------------------------------------------------------------

def render(name, size):
    bg, shapes = SCENES[name]()
    rows = bytearray()
    n = SS * SS

    for py in range(size):
        rows.append(0)                                  # PNG filter: none
        for px in range(size):
            r = g = b = a = 0.0
            for sy in range(SS):
                for sx in range(SS):
                    x = (px + (sx + 0.5) / SS) / size
                    y = (py + (sy + 0.5) / SS) / size
                    if (x - 0.5) ** 2 + (y - 0.5) ** 2 > 0.25:
                        continue
                    c = list(bg(x, y))
                    for test, (cr, cg, cb, ca) in shapes:
                        if test(x, y):
                            t = ca / 255
                            c[0] += (cr - c[0]) * t
                            c[1] += (cg - c[1]) * t
                            c[2] += (cb - c[2]) * t
                    r += c[0]
                    g += c[1]
                    b += c[2]
                    a += 1
            if a == 0:
                rows += b"\0\0\0\0"
            else:
                rows += bytes((int(r / a + 0.5), int(g / a + 0.5), int(b / a + 0.5),
                               int(255 * a / n + 0.5)))
    return png(size, size, bytes(rows))


def png(w, h, raw):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    # The line every file this project writes carries, as a text chunk
    # before the pixels: it is how `assets2c.py` knows the picture is
    # Kosmos's own rather than vendored data with no licence beside it.
    own = b"Copyright\0Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE."

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
            + chunk(b"tEXt", own) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2

    out = sys.argv[1]
    sizes = [int(s) for s in sys.argv[2:]] or [48, 112]
    os.makedirs(out, exist_ok=True)

    for name in NAMES:
        for size in sizes:
            with open(os.path.join(out, "%s-%d.png" % (name, size)), "wb") as f:
                f.write(render(name, size))

    print("avatars: %d pictures at %s pixels in %s" % (len(NAMES), " and ".join(map(str, sizes)), out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
