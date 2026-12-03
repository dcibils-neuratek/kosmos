#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Kosmos Write's templates as `.write` files (`docs/office.md` O4).

The documents are `tools/write_templates.lua`, made and checked there by
`writedoc` on this Mac; this puts each in the zip a `.write` file is -
`document` first, as `docfile.lua` writes it - and the build carries them in
the image as `/Kosmos/Templates/write/`.

No `preview.png`: a page cannot be drawn here, so the chooser draws a
template's first page itself from its text, as it does for any document
saved before previews.

The zips are the same bytes every time - a fixed date, deflated at one
level - so a build that did not change a template does not change the image.

Usage: write_templates.py <folder> [host lua]
"""

import os
import subprocess
import sys
import zipfile

NAMES = ["Blank", "Letter", "Report", "Essay", "CV"]


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__.strip().splitlines()[-1])

    out = sys.argv[1]
    lua = sys.argv[2] if len(sys.argv) > 2 else "build/host/lua"
    os.makedirs(out, exist_ok=True)

    done = subprocess.run([lua, "tools/write_templates.lua", out],
                          capture_output=True, text=True)

    if done.returncode != 0:
        raise SystemExit("write_templates.lua failed:\n" + done.stdout + done.stderr)

    for name in NAMES:
        text_path = os.path.join(out, name + ".document")

        with open(text_path, "rb") as f:
            text = f.read()

        os.remove(text_path)

        info = zipfile.ZipInfo("document", date_time=(2026, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.create_system = 3
        info.external_attr = 0o644 << 16
        path = os.path.join(out, name + ".write")

        with zipfile.ZipFile(path + ".tmp", "w") as z:
            z.writestr(info, text, compresslevel=9)

        os.replace(path + ".tmp", path)

    print(done.stdout.strip())
    print("%s: %d templates" % (out, len(NAMES)))


if __name__ == "__main__":
    main()
