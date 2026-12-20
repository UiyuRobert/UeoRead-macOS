#!/bin/bash
# Optional local assembly. Only use a trusted, compatible Resources directory.
set -euo pipefail
if [[ $# != 1 ]]; then
    echo 'Usage: ./scripts/assemble.sh /path/to/UeoRead.app/Contents/Resources' >&2
    exit 2
fi
resources="$(cd "$1" && pwd -P)"
cd "$(dirname "$0")/.."
app="$PWD/out/UeoRead.app"
for file in bin/neoread-server bin/node web/content.html processor/main.mjs agent/dist/main.mjs markdown/native-markdown.js markdown/native-math.js markdown/native-code.js; do
    [[ -f "$resources/$file" ]] || { echo "Missing runtime file: $file" >&2; exit 1; }
done
[[ ! -e "$app" ]] || { echo "Move the existing out/UeoRead.app away first." >&2; exit 1; }
binary="out/UeoRead Models.app/Contents/MacOS/UeoRead"
if [[ ! -x "$binary" ]]; then ./scripts/build.sh; fi
codesign --verify --deep --strict "out/UeoRead Models.app"
mkdir -p "$app/Contents/MacOS"
cp "$binary" "$app/Contents/MacOS/UeoRead"
sed "s/__VERSION__/$(cat VERSION)/g" Info.plist > "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
dest="$app/Contents/Resources"
mkdir -p "$dest"
for name in agent bin processor markdown web cite-plugins icon.icns LICENSE.node.txt; do
    if [[ -e "$resources/$name" ]]; then ditto --norsrc --noextattr "$resources/$name" "$dest/$name"; fi
done
cp release-notes.json "$dest/"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
"$app/Contents/MacOS/UeoRead" --native-smoke
printf 'Local build ready at %s\n' "$app"
