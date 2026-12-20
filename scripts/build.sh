#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
version="$(cat VERSION)"
mkdir -p out
flags=(-c release -Xswiftc -file-prefix-map -Xswiftc "$root=/src" -Xswiftc -debug-prefix-map -Xswiftc "$root=/src")
xcrun swift build "${flags[@]}" --product UeoRead
products="$(xcrun swift build "${flags[@]}" --show-bin-path)"
app="$root/out/UeoRead Models.app"
if [[ -e "$app" ]]; then
    echo 'out/UeoRead Models.app already exists. Move it away before rebuilding.' >&2
    exit 1
fi
mkdir -p "$app/Contents/MacOS"
cp "$products/UeoRead" "$app/Contents/MacOS/UeoRead"
xcrun strip -S -x "$app/Contents/MacOS/UeoRead"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>UeoRead</string>
<key>CFBundleIdentifier</key><string>org.ueoread.preview</string>
<key>CFBundleName</key><string>UeoRead Models</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
printf 'Built %s\n' "$app"
