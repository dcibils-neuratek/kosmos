#!/bin/sh
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
#
# Builds Kosmos Launcher as a universal application - Apple silicon and
# Intel in one binary - and zips it for a release:
#
#   sh host/launcher/Scripts/bundle.sh
#
#   build/hostlauncher/Kosmos Launcher.app
#   build/hostlauncher/Kosmos-Launcher-<version>.zip
#
# The version is `Launcher.version` in Sources/LauncherCore/Version.swift,
# so the zip's name and the About window say the same thing.
#
# Not signed with a Developer ID (docs/hostlauncher.md, decision 4). The
# bundle is signed ad hoc, which is what lets macOS offer Open Anyway in
# Privacy & Security for it rather than calling it damaged.

set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
repo=$(cd "$here/../.." && pwd)
out="$repo/build/hostlauncher"
min_macos="14.0"

version=$(sed -n 's/.*static let version = "\([^"]*\)".*/\1/p' "$here/Sources/LauncherCore/Version.swift")
[ -n "$version" ] || { echo "no version in Version.swift" >&2; exit 1; }

set -- -c release --arch arm64 --arch x86_64 --package-path "$here" --build-path "$out/swift"
swift build "$@"
bin="$(swift build "$@" --show-bin-path)/KosmosLauncher"
lipo -info "$bin"
lipo "$bin" -verify_arch arm64 x86_64

app="$out/Kosmos Launcher.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Kosmos Launcher"

iconset="$out/AppIcon.iconset"
rm -rf "$iconset"
swift "$here/Scripts/icon.swift" "$iconset"
iconutil -c icns -o "$app/Contents/Resources/AppIcon.icns" "$iconset"
rm -rf "$iconset"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>                 <string>Kosmos Launcher</string>
    <key>CFBundleDisplayName</key>          <string>Kosmos Launcher</string>
    <key>CFBundleExecutable</key>           <string>Kosmos Launcher</string>
    <key>CFBundleIdentifier</key>           <string>com.github.dcibils-neuratek.kosmos-launcher</string>
    <key>CFBundlePackageType</key>          <string>APPL</string>
    <key>CFBundleShortVersionString</key>   <string>$version</string>
    <key>CFBundleVersion</key>              <string>$version</string>
    <key>CFBundleIconFile</key>             <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>       <string>$min_macos</string>
    <key>LSApplicationCategoryType</key>    <string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key>      <true/>
    <key>NSPrincipalClass</key>             <string>NSApplication</string>
    <key>NSHumanReadableCopyright</key>     <string>Kosmos. Copyright (c) 2026 Diego Cibils. MIT.</string>
</dict>
</plist>
PLIST
plutil -lint "$app/Contents/Info.plist"

codesign --force --sign - "$app"
codesign --verify --verbose "$app"

zip="$out/Kosmos-Launcher-$version.zip"
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"

echo "app: $app ($(du -sh "$app" | cut -f1))"
echo "zip: $zip ($(du -h "$zip" | cut -f1))"
