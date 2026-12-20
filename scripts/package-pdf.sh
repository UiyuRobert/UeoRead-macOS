#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(cat VERSION)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
mkdir -p out
work="$(mktemp -d "$PWD/out/PDFBuild.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
app="$work/UeoRead PDF.app"
bin="$app/Contents/MacOS"
res="$app/Contents/Resources"
mkdir -p "$bin" "$res" "$work/Reader.iconset"
# Compile this independent target only. No ReaderKit or external runtime is linked.
for arch in arm64 x86_64; do
    xcrun swiftc -O -whole-module-optimization -parse-as-library -swift-version 5 \
        -target "$arch-apple-macos14.0" -sdk "$(xcrun --show-sdk-path)" \
        -file-prefix-map "$PWD=/src" -debug-prefix-map "$PWD=/src" \
        -module-name UeoReadPDF Sources/UeoReadPDF/*.swift -o "$work/reader-$arch"
done
xcrun lipo -create "$work/reader-arm64" "$work/reader-x86_64" -output "$bin/UeoReadPDF"
xcrun strip -S -x "$bin/UeoReadPDF"
archs="$(xcrun lipo -archs "$bin/UeoReadPDF")"
[[ "$archs" == "x86_64 arm64" || "$archs" == "arm64 x86_64" ]] || { echo "Unexpected architectures: $archs" >&2; exit 1; }
xcrun swift scripts/PDFIcon.swift "$work/Reader.iconset"
iconutil -c icns "$work/Reader.iconset" -o "$res/Reader.icns"
cp LICENSE "$res/LICENSE.txt"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>UeoReadPDF</string>
    <key>CFBundleName</key><string>UeoRead PDF</string>
    <key>CFBundleDisplayName</key><string>UeoRead PDF</string>
    <key>CFBundleIdentifier</key><string>org.ueoread.pdf</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>Reader.icns</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.books</string>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleLocalizations</key><array><string>zh_CN</string></array>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleDocumentTypes</key><array><dict>
        <key>CFBundleTypeName</key><string>PDF Document</string>
        <key>CFBundleTypeRole</key><string>Viewer</string>
        <key>LSHandlerRank</key><string>Alternate</string>
        <key>LSItemContentTypes</key><array><string>com.adobe.pdf</string></array>
    </dict></array>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
name="UeoRead-PDF-$version-macOS-universal"
(cd "$work" && COPYFILE_DISABLE=1 /usr/bin/zip -q -X -r "$name.zip" "UeoRead PDF.app")
mkdir "$work/image"
ditto --norsrc --noextattr "$app" "$work/image/UeoRead PDF.app"
ln -s /Applications "$work/image/Applications"
hdiutil create -quiet -fs HFS+ -format UDZO -volname "UeoRead PDF $version" -srcfolder "$work/image" "$work/$name.dmg"
hdiutil verify -quiet "$work/$name.dmg"
mv "$work/$name.zip" "$work/$name.dmg" out/
(cd out && shasum -a 256 "$name.dmg" "$name.zip" > "$name.sha256")
printf 'Built out/%s.dmg and .zip\n' "$name"
