#!/bin/sh
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
#
# Builds Kosmos Launcher for Windows on this Mac, and zips it:
#
#   sh host/launcher-windows/Scripts/publish.sh
#
# gives build/hostlauncher-win/Kosmos-Launcher-Windows-<version>.zip, one
# folder holding "Kosmos Launcher.exe" - self-contained for win-x64, so the
# PC needs no .NET of its own - and the README. The icon is drawn by the
# Mac launcher's own icon.swift and packed into an .ico here. Nothing is
# signed: SmartScreen asks once (README.md).

set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
repo=$(cd "$here/../.." && pwd)
. "$here/Scripts/env.sh"

version=$(sed -n 's/.*Version = "\([0-9.]*\)".*/\1/p' "$here/LauncherCore/Version.cs" | head -1)
[ -n "$version" ] || { echo "publish: no version in LauncherCore/Version.cs" >&2; exit 1; }

# The icon: PNGs at Windows's sizes from icon.swift, packed into one .ico
# whose entries are PNGs, which every Windows since Vista reads.
icon="$win/icon"
rm -rf "$icon"
mkdir -p "$icon"
swift "$repo/host/launcher/Scripts/icon.swift" "$icon/set.iconset"
python3 -I - "$icon/set.iconset" "$icon/kosmos.ico" <<'EOF'
import struct, sys, os
src, out = sys.argv[1], sys.argv[2]
names = {16: "icon_16x16.png", 32: "icon_32x32.png", 48: None, 64: "icon_32x32@2x.png",
         128: "icon_128x128.png", 256: "icon_256x256.png"}
entries = []
for size, name in names.items():
    if name is None:
        continue
    with open(os.path.join(src, name), "rb") as f:
        entries.append((size, f.read()))
head = struct.pack("<HHH", 0, 1, len(entries))
offset = 6 + 16 * len(entries)
table, blobs = b"", b""
for size, data in entries:
    dim = 0 if size >= 256 else size
    table += struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(data), offset + len(blobs))
    blobs += data
with open(out, "wb") as f:
    f.write(head + table + blobs)
EOF

out="$win/publish"
rm -rf "$out"
dotnet publish "$here/KosmosLauncher/KosmosLauncher.csproj" -c Release -r win-x64 --self-contained true \
    -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true \
    -p:EnableCompressionInSingleFile=true -p:DebugType=none -p:GenerateDocumentationFile=false \
    -o "$out/Kosmos Launcher"

cp "$here/README.md" "$out/Kosmos Launcher/README.md"
zip="$win/Kosmos-Launcher-Windows-$version.zip"
rm -f "$zip"
(cd "$out" && zip -qr -X "$zip" "Kosmos Launcher")
ls -l "$out/Kosmos Launcher"
ls -l "$zip"
