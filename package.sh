#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
app="$(./build.sh --universal)"
executable="$app/Contents/MacOS/MailTranslate"
archive="$PWD/.build/Mail-Translate-macOS.zip"

architectures=" $(xcrun lipo -archs "$executable") "
if [[ "$architectures" != *" arm64 "* || "$architectures" != *" x86_64 "* ]]; then
    printf 'Expected arm64 and x86_64, got:%s\n' "$architectures" >&2
    exit 1
fi
"$executable" --self-test >&2
/usr/bin/ditto -c -k --norsrc --noextattr --keepParent "$app" "$archive"
/usr/bin/zip -q -X "$archive" AGENTS.md
/usr/bin/unzip -tq "$archive" >&2
printf '%s\n' "$archive"
