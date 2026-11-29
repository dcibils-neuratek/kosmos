#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The pictures `book_shots.py` took, into the Kosmos Book.

Each PNG in build/book-shots becomes a JPEG in book/images/apps/, and
book/using/applications.html gets, under each section's table, a grid of
that section's pictures between two markers this script owns:

    <!-- shots:Everyday work -->  ...  <!-- /shots -->

so running it again replaces what it wrote before. The desktop picture
replaces book/images/desktop-gallery.jpg.

    make book-shots && python3 tools/book_gallery.py
"""

import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SHOTS = os.path.join(ROOT, "build", "book-shots")
IMAGES = os.path.join(ROOT, "book", "images", "apps")
PAGE = os.path.join(ROOT, "book", "using", "applications.html")

# Section, then (picture, the application's name in the book).
SECTIONS = [
    ("Everyday work", [
        ("tracker", "Tracker"), ("terminal", "Terminal"), ("texteditor", "Text Editor"),
        ("writer", "Kosmos Write"), ("pdfview", "PDF Viewer"), ("reader", "Reader"),
        ("mail", "Mail"), ("jetski", "JetSki"), ("maps", "Maps"), ("xavier", "Xavier"),
        ("automations", "Automations"), ("calc", "Calculator"), ("shortcuts", "Shortcuts")]),
    ("Pictures, sound and film", [
        ("photo", "Photo Viewer"), ("camera", "Camera"), ("music", "Music"),
        ("video", "Video Player"), ("groove", "Groove"), ("cafesa3d", "Cafesa3D"),
        ("paint", "Paint"), ("mixer", "Sound Mixer")]),
    ("Games", [("flight", "Flight")]),
    ("The system", [
        ("sysmon", "System Monitor"), ("machine", "About This Machine"),
        ("about", "About Kosmos"), ("logview", "Log Viewer"), ("drives", "Drives"),
        ("packages", "Packages"), ("passwords", "Passwords"), ("servers", "Servers"),
        ("sandboxes", "Sandboxes"), ("llmmon", "LLM Monitor")]),
    ("Preferences", [
        ("preferences", "Preferences"), ("network", "Network"), ("scheduler", "Scheduler"),
        ("launcheredit", "Launcher Editor")]),
    ("Development", [
        ("ide", "Kosmos IDE"), ("gallery", "Widget Gallery"), ("hello-win", "Hello Window"),
        ("sysbench", "System Benchmark")]),
    ("Demos", [
        ("glgears", "Gears"), ("cube3d", "Cube"), ("fractal", "GPU Fractal"),
        ("solar", "Solar System"), ("plasma", "Plasma"), ("blocks", "Falling Blocks")]),
    ("Parts of the desktop", [
        ("launchpad", "The launcher pad"), ("notifications", "Notifications")]),
]


def jpeg(src, dst, width=1400):
    subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "82",
                    "--resampleWidth", str(width), src, "--out", dst],
                   check=True, capture_output=True)


def size(path):
    out = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", path],
                         check=True, capture_output=True, text=True).stdout
    return int(re.search(r"pixelWidth: (\d+)", out).group(1)), \
        int(re.search(r"pixelHeight: (\d+)", out).group(1))


def main():
    version = open(os.path.join(ROOT, "VERSION")).read().strip()
    os.makedirs(IMAGES, exist_ok=True)
    page = open(PAGE, encoding="utf-8").read()
    page = re.sub(r"\n<!-- shots:[^>]*-->.*?<!-- /shots -->\n", "\n", page, flags=re.S)
    missing = []

    for section, apps in SECTIONS:
        figures = []

        for name, title in apps:
            src = os.path.join(SHOTS, name + ".png")

            if not os.path.exists(src):
                missing.append(name)
                continue

            w, h = size(src)
            dst = os.path.join(IMAGES, name + ".jpg")
            jpeg(src, dst, min(w, 1400))
            w2, h2 = size(dst)
            figures.append(
                '<figure class="shot"><img src="../images/apps/%s.jpg" alt="%s, in the Night look." '
                'width="%d" height="%d" loading="lazy">\n<figcaption>%s</figcaption></figure>'
                % (name, title, w2, h2, title))

        if not figures:
            continue

        block = ('\n<!-- shots:%s -->\n<div class="shots">\n%s\n</div>\n'
                 '<p class="shots-note">In the Night look, Kosmos %s.</p>\n<!-- /shots -->\n'
                 % (section, "\n".join(figures), version))
        heading = "<h2>%s</h2>" % section
        at = page.find(heading)

        if at < 0:
            sys.exit("book_gallery: no %s in %s" % (heading, PAGE))

        end = page.find("</table>", at)
        nxt = page.find("<h2>", at + len(heading))

        if end < 0 or (nxt >= 0 and end > nxt):
            end = nxt - 1                   # a section without a table
            page = page[:end] + block + page[end:]
        else:
            end += len("</table>")
            page = page[:end] + block + page[end:]

    open(PAGE, "w", encoding="utf-8").write(page)

    desktop = os.path.join(SHOTS, "desktop.png")
    if os.path.exists(desktop):
        jpeg(desktop, os.path.join(ROOT, "book", "images", "desktop-gallery.jpg"), 1920)

    print("book_gallery: %d sections; missing: %s" % (len(SECTIONS), ", ".join(missing) or "none"))


if __name__ == "__main__":
    main()
