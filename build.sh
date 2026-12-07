#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")" && pwd)"
app="$project/.build/Mail Translate.app"
executable="$app/Contents/MacOS/MailTranslate"

case "$#:${1:-}" in
    "0:") archs=("$(uname -m)") ;;
    "1:--universal") archs=(arm64 x86_64) ;;
    *) printf 'Usage: %s [--universal]\n' "$0" >&2; exit 2 ;;
esac

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$project/.build/module-cache"
cp "$project/Info.plist" "$app/Contents/Info.plist"

sdk="$(xcrun --show-sdk-path)"
cd "$project"
executables=()
for arch in "${archs[@]}"; do
    slice="$project/.build/MailTranslate-$arch"
    xcrun swiftc -swift-version 6 -O -target "$arch-apple-macosx26.0" \
        -file-prefix-map "$project=." \
        -module-cache-path "$project/.build/module-cache" \
        -Xcc -I -Xcc "$sdk/usr/include/libxml2" \
        Sources/*.swift -o "$slice"
    executables+=("$slice")
done
if [[ "${#executables[@]}" == 1 ]]; then
    cp "${executables[0]}" "$executable"
else
    xcrun lipo -create "${executables[@]}" -output "$executable"
fi

for script in Selection Message; do
    /usr/bin/osacompile -o "$app/Contents/Resources/$script.scpt" "$project/MailScripts/$script.applescript"
done

codesign --force --sign - --identifier local.mail-translate \
    --entitlements "$project/Entitlements.plist" "$app"
codesign --verify --strict "$app"
printf '%s\n' "$app"
