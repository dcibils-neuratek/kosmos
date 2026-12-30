#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Compare the SVG Kit's drawings with headless Chrome's.

    python3 tools/svg_compare.py TEST_SVG WORK OUT FILE...

TEST_SVG is the host test, whose `--render` draws a file. Each FILE is drawn
by both at 16, 32, 64 and 256 pixels on white. Prints the mean difference of
a channel, 0 to 255, and writes contact sheets to OUT, the kit's drawing on
the left of each pair and Chrome's on the right.
"""

import os
import re
import struct
import subprocess
import sys
import zlib

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
SIZES = (16, 32, 64, 256)
WIDE = 1536


def read_png(path):
    """A PNG of 8-bit RGB or RGBA as (width, height, rows of RGB bytes)."""
    data = open(path, "rb").read()
    at, idat = 8, b""

    while at < len(data):
        n, kind = struct.unpack(">I4s", data[at:at + 8])
        body = data[at + 8:at + 8 + n]
        if kind == b"IHDR":
            w, h, depth, colour = struct.unpack(">IIBB", body[:10])
            assert depth == 8 and colour in (2, 6)
        elif kind == b"IDAT":
            idat += body
        at += 12 + n

    step = 3 if colour == 2 else 4
    raw, rows = zlib.decompress(idat), []
    last = bytearray(w * step)

    for y in range(h):
        start = y * (w * step + 1)
        how, row = raw[start], bytearray(raw[start + 1:start + 1 + w * step])
        for i in range(w * step):
            a = row[i - step] if i >= step else 0
            b = last[i]
            c = last[i - step] if i >= step else 0
            if how == 1:
                row[i] = (row[i] + a) & 255
            elif how == 2:
                row[i] = (row[i] + b) & 255
            elif how == 3:
                row[i] = (row[i] + (a + b) // 2) & 255
            elif how == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                near = a if pa <= pb and pa <= pc else b if pb <= pc else c
                row[i] = (row[i] + near) & 255
        last = row
        if step == 4:
            row = bytearray(v for i, v in enumerate(row) if i % 4 != 3)
        rows.append(row)

    return w, h, rows


def write_png(path, rows):
    def part(kind, body):
        return (struct.pack(">I", len(body)) + kind + body
                + struct.pack(">I", zlib.crc32(kind + body)))

    raw = b"".join(b"\0" + bytes(r) for r in rows)
    head = struct.pack(">IIBBBBB", len(rows[0]) // 3, len(rows), 8, 2, 0, 0, 0)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + part(b"IHDR", head)
                + part(b"IDAT", zlib.compress(raw)) + part(b"IEND", b""))


def shape(path):
    """Width over height, from the viewBox."""
    m = re.search(r'viewBox="([^"]*)"', open(path).read())
    v = [float(x) for x in re.split(r"[ ,]+", m.group(1).strip())]
    return v[2] / v[3]


def main():
    test, work, out, files = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
    everything = []

    for size in SIZES:
        # Every picture of one size on one page, on whole pixels.
        cells, x, y, row = [], 0, 0, 0
        for path in files:
            w = size if abs(shape(path) - 1) < 0.01 else 2 * size
            h = size if w == size else int(2 * size / shape(path) + 0.5)
            if x + w > WIDE:
                x, y, row = 0, y + row, 0
            cells.append((path, x, y, w, h))
            x, row = x + w, max(row, h)
        tall = max(y + row, 600)        # Chrome refuses a very low window

        page = os.path.join(work, "page%d.html" % size)
        shot = os.path.join(work, "chrome%d.png" % size)
        with open(page, "w") as f:
            f.write("<!doctype html><style>*{margin:0}img{position:absolute}"
                    "body{background:#fff}</style>")
            for path, cx, cy, w, h in cells:
                f.write('<img src="file://%s" style="left:%dpx;top:%dpx;width'
                        ':%dpx;height:%dpx">' % (path, cx, cy, w, h))
        subprocess.run([CHROME, "--headless=new", "--disable-gpu",
                        "--hide-scrollbars", "--force-device-scale-factor=1",
                        "--force-color-profile=srgb", "--no-first-run",
                        "--user-data-dir=" + os.path.join(work, "profile"),
                        "--window-size=%d,%d" % (WIDE, tall),
                        "--screenshot=" + shot, "file://" + page],
                       check=True, capture_output=True, timeout=120)
        cw, ch, chrome = read_png(shot)
        assert cw >= WIDE and ch >= tall, (cw, ch, tall)

        sheet = [bytearray(b"\xff" * (WIDE * 6)) for _ in range(tall)]
        scores = []
        for path, cx, cy, w, h in cells:
            raw = os.path.join(work, "one.raw")
            subprocess.run([test, "--render", str(w), str(h), raw, path],
                           check=True)
            px = struct.unpack("<%dI" % (w * h), open(raw, "rb").read())
            total = worst = far = 0
            for r in range(h):
                mine = bytearray()
                for p in px[r * w:(r + 1) * w]:
                    mine += bytes(((p >> 16) & 255, (p >> 8) & 255, p & 255))
                theirs = chrome[cy + r][cx * 3:(cx + w) * 3]
                for a, b in zip(mine, theirs):
                    d = abs(a - b)
                    total += d
                    worst = max(worst, d)
                    far += d > 32
                sheet[cy + r][cx * 3:(cx + w) * 3] = mine
                at = (WIDE + cx) * 3
                sheet[cy + r][at:at + w * 3] = theirs
            n = w * h * 3
            scores.append((total / n, worst, 100.0 * far / n,
                           os.path.basename(path)))
        write_png(os.path.join(out, "sheet%d.png" % size), sheet)

        kept = [s for s in scores
                if s[3] not in ("kosmos-nebula.svg", "kosmos-shards.svg")]
        print("%3d px: mean difference %.3f of 255 over %d files; %.2f%% of "
              "channels differ by more than 32" % (
                  size, sum(s[0] for s in kept) / len(kept), len(kept),
                  sum(s[2] for s in kept) / len(kept)))
        for s in sorted(scores, reverse=True)[:7]:
            print("      %6.3f  worst %3d  %5.2f%%  %s" % s)
        everything += scores


main()
