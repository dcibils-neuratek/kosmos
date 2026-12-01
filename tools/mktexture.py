#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Makes `assets/images/test-texture.jpg`: a rough picture for the glass
suite to measure frost against (`tools/run_glass.py`).

Glass is a blur, and a blur can only be seen over something it smooths:
every row of the picture must change a lot from pixel to pixel, and drift
over a long stretch, so that a frosted ground reads smooth *and* drifting
beside it. Kosmos's own wallpapers are smooth shapes and gradients, which
is what they should be, and over them the check had nothing to measure.

Slow waves of colour with grain on top, 960 by 540 - filled to the screen,
which doubles each pixel and still leaves the grain - written as a PPM and
turned into a JPEG by `sips`. Committed rather than made by the build, as
`test-quads.jpg` is, so the suite's bytes never move.

Usage: python3 tools/mktexture.py [OUT]
"""

import math
import os
import random
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scratch  # noqa: E402

W, H = 960, 540


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "assets/images/test-texture.jpg"
    rnd = random.Random(1201)
    rows = bytearray()
    for y in range(H):
        for x in range(W):
            u, v = x / W, y / H
            r = 120 + 70 * math.sin(6.0 * u + 2.0 * v)
            g = 110 + 60 * math.sin(4.0 * v - 3.0 * u + 1.0)
            b = 130 + 70 * math.sin(5.0 * (u + v) + 2.0)
            grain = rnd.randint(-40, 40)
            rows += bytes(max(0, min(255, int(c + grain))) for c in (r, g, b))
    ppm = scratch.path("texture.ppm")
    with open(ppm, "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H) + rows)
    subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "70", ppm, "--out", out],
                   check=True, stdout=subprocess.DEVNULL)
    print("%s: %d bytes" % (out, os.path.getsize(out)))


if __name__ == "__main__":
    main()
