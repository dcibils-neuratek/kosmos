#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""One file of the phone mockup, to open on a phone without a network.

    python3 tools/mobilebundle.py    # writes build/mobile/kosmos-phone.html

Reads docs/mobile-phone.html and puts every icon, font and wallpaper it
names inside it as a data: address. The wallpapers are made smaller with
sips first. Fails if anything outside the file is still named in it.
"""

import base64
import pathlib
import re
import subprocess
import sys

import scratch

ROOT = pathlib.Path(__file__).resolve().parent.parent
PAGE = ROOT / "docs" / "mobile-phone.html"
OUT = ROOT / "build" / "mobile" / "kosmos-phone.html"
LIMIT = 5 * 1024 * 1024
WALLPAPER = 2560    # the longest side, in pixels
KINDS = {".png": "image/png", ".jpg": "image/jpeg", ".ttf": "font/ttf"}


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


def main():
    page = PAGE.read_text(encoding="utf-8")
    page, count = re.subn(r"\.\./assets/[\w./-]+", data_uri, page)
    left = re.findall(r"""(?:src|href)=["'](?:https?:)?//|url\(["']?https?:|\.\./""", page)
    if left:
        sys.exit(f"mobilebundle: still names something outside: {left}")
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(page, encoding="utf-8")
    size = OUT.stat().st_size
    if size > LIMIT:
        sys.exit(f"mobilebundle: {size / 1048576:.1f} MB is over 5 MB")
    print(f"{OUT}: {count} files inside, {size / 1048576:.1f} MB")


if __name__ == "__main__":
    main()
