#!/bin/sh
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
#
# Writes LauncherCore.Tests/Fixtures/mac-commands.json: what the Mac
# launcher's core (host/launcher/Sources/LauncherCore) hands QEMU for a list
# of settings, for the Windows core's tests to be held to. Run it on a Mac
# whenever the Mac core's command line changes:
#
#   sh host/launcher-windows/Scripts/fixtures.sh

set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
repo=$(cd "$here/../.." && pwd)
out="$repo/build/hostlauncher-win/fixtures"
mkdir -p "$out"

swiftc -O -o "$out/mac-commands" \
    "$repo"/host/launcher/Sources/LauncherCore/*.swift \
    "$here/Scripts/fixtures/main.swift"
"$out/mac-commands" "$here/LauncherCore.Tests/Fixtures/mac-commands.json"
