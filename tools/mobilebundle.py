#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""One file of the phone mockup, to open on a phone without a network.

    python3 tools/mobilebundle.py                  # build/mobile/kosmos-phone.html
    python3 tools/mobilebundle.py --out-dir DIR    # a folder to put on a web server

Reads docs/mobile-phone.html and puts every icon, font and wallpaper it
names inside it as a data: address. The wallpapers are made smaller with
sips first. Fails if anything outside the file is still named in it.

With --out-dir the page is DIR/index.html, and beside it are what a phone
wants to put it on the home screen: manifest.webmanifest and the icons,
drawn from assets/brand/kosmos-k-white.svg. Only that page links to them.
"""

import argparse
import base64
import json
import math
import pathlib
import re
import struct
import subprocess
import sys
import zlib

import scratch

ROOT = pathlib.Path(__file__).resolve().parent.parent
PAGE = ROOT / "docs" / "mobile-phone.html"
OUT = ROOT / "build" / "mobile" / "kosmos-phone.html"
LETTER = ROOT / "assets" / "brand" / "kosmos-k-white.svg"
LIMIT = 5 * 1024 * 1024
WALLPAPER = 2560    # the longest side, in pixels
KINDS = {".png": "image/png", ".svg": "image/svg+xml", ".jpg": "image/jpeg", ".ttf": "font/ttf"}
GROUND = (21, 26, 48)

# Name, side in pixels, how much of the side the K takes, and its purpose.
# Android may cut a maskable icon down to a circle of 80 per cent.
ICONS = [
    ("icon-192.png", 192, 0.62, "any"),
    ("icon-512.png", 512, 0.62, "any"),
    ("icon-maskable-192.png", 192, 0.46, "maskable"),
    ("icon-maskable-512.png", 512, 0.46, "maskable"),
    ("apple-touch-icon.png", 180, 0.60, None),
]
LINKS = ('<link rel="manifest" href="manifest.webmanifest">\n'
         '<link rel="icon" type="image/png" href="icon-192.png">\n'
         '<link rel="apple-touch-icon" sizes="180x180" href="apple-touch-icon.png">\n')


def small_wallpaper(path):
    """The bytes of a wallpaper scaled to WALLPAPER pixels."""
    out = pathlib.Path(scratch.directory("mobilebundle")) / path.name
    subprocess.run(
        ["sips", "-Z", str(WALLPAPER), "-s", "formatOptions", "72",
         str(path), "--out", str(out)],
        check=True, stdout=subprocess.DEVNULL)
    return out.read_bytes()


def data_uri(match):
    path = (PAGE.parent / match.group(0)).resolve()
    data = (small_wallpaper(path) if path.parent.name == "wallpapers"
            else path.read_bytes())
    return f"data:{KINDS[path.suffix]};base64,{base64.b64encode(data).decode()}"


def letter():
    """The K's convex shapes as lists of points, leaned as its SVG leans them."""
    svg = LETTER.read_text(encoding="utf-8")
    skew, dx = map(float, re.search(
        r"skewX\((-?\d+)\) translate\((\d+) 0\)", svg).groups())
    shapes = [[(x, y), (x + w, y), (x + w, y + h), (x, y + h)]
              for x, y, w, h in (map(float, m) for m in re.findall(
                  r'<rect x="(\d+)" y="(\d+)" width="(\d+)" height="(\d+)"', svg))]
    shapes += [[tuple(map(float, p.split(","))) for p in points.split()]
               for points in re.findall(r'points="([^"]+)"', svg)]
    lean = math.tan(math.radians(skew))
    return [[(x + dx + lean * y, y) for x, y in shape] for shape in shapes]


def icon(side, share):
    """An opaque PNG of the white K on GROUND, `share` of `side` across."""
    shapes = letter()
    xs, ys = zip(*(p for shape in shapes for p in shape))
    scale = side * share / max(max(xs) - min(xs), max(ys) - min(ys))
    left = side / 2 - scale * (min(xs) + max(xs)) / 2
    top = side / 2 - scale * (min(ys) + max(ys)) / 2
    shapes = [[(left + scale * x, top + scale * y) for x, y in s] for s in shapes]
    lines, fine = [], 8
    for row in range(side):
        cover = [0.0] * side
        for k in range(fine):
            y = row + (k + 0.5) / fine
            for shape in shapes:
                hits = [x0 + (y - y0) * (x1 - x0) / (y1 - y0)
                        for (x0, y0), (x1, y1) in zip(shape, shape[1:] + shape[:1])
                        if (y0 <= y) != (y1 <= y)]
                if hits:
                    a, b = min(hits), max(hits)
                    for x in range(int(a), min(side, int(b) + 1)):
                        cover[x] += (min(b, x + 1) - max(a, x)) / fine
        lines.append(b"\0" + bytes(
            round(g + (255 - g) * min(1.0, c)) for c in cover for g in GROUND))

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body))

    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", side, side, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(b"".join(lines), 9))
            + chunk(b"IEND", b""))


def manifest():
    ground = "#%02x%02x%02x" % GROUND
    return {
        "name": "Kosmos", "short_name": "Kosmos",
        "start_url": "./", "scope": "./",
        "display": "fullscreen", "display_override": ["fullscreen", "standalone"],
        "orientation": "any",
        "background_color": ground, "theme_color": ground,
        "icons": [{"src": name, "sizes": f"{side}x{side}", "type": "image/png",
                   "purpose": purpose}
                  for name, side, _, purpose in ICONS if purpose],
    }


def main():
    parser = argparse.ArgumentParser(description="Bundle the phone mockup.")
    parser.add_argument("--out-dir", type=pathlib.Path,
                        help="write a folder with index.html, a manifest and icons")
    folder = parser.parse_args().out_dir
    out = folder / "index.html" if folder else OUT

    page = PAGE.read_text(encoding="utf-8")
    page, count = re.subn(r"\.\./assets/[\w./-]+", data_uri, page)
    left = re.findall(r"""(?:src|href)=["'](?:https?:)?//|url\(["']?https?:|\.\./""", page)
    if left:
        sys.exit(f"mobilebundle: still names something outside: {left}")
    out.parent.mkdir(parents=True, exist_ok=True)
    if folder:
        page = page.replace("<title>", LINKS + "<title>", 1)
        (folder / "manifest.webmanifest").write_text(
            json.dumps(manifest(), indent=2) + "\n", encoding="utf-8")
        for name, side, share, _ in ICONS:
            (folder / name).write_bytes(icon(side, share))
    out.write_text(page, encoding="utf-8")
    size = out.stat().st_size
    if size > LIMIT:
        sys.exit(f"mobilebundle: {size / 1048576:.1f} MB is over 5 MB")
    print(f"{out}: {count} files inside, {size / 1048576:.1f} MB")


if __name__ == "__main__":
    main()
