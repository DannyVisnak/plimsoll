#!/usr/bin/env bash
set -euo pipefail
app="${1:-dist/Plimsoll.app}"
[[ "$(uname -s)" == Darwin ]] || { echo "bundle verification requires macOS tools" >&2; exit 1; }
[[ -d "$app" ]] || { echo "app bundle not found: $app" >&2; exit 1; }
info="$app/Contents/Info.plist"
[[ -f "$info" ]] || { echo "missing Info.plist" >&2; exit 1; }
plutil -lint "$info"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info")" == io.github.dannyvnak.plimsoll ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :LSUIElement' "$info")" == true ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$info")" == 14.0 ]]
for name in PlimsollApp plimsoll; do
  binary="$app/Contents/MacOS/$name"
  [[ -x "$binary" ]] || { echo "missing executable: $binary" >&2; exit 1; }
  [[ "$(lipo -archs "$binary")" == arm64 ]] || { echo "$name is not arm64-only" >&2; exit 1; }
done
# Safe CLI-only smoke check; no app launch or hardware probes/mutations.
"$app/Contents/MacOS/plimsoll" --help >/dev/null
"$app/Contents/MacOS/plimsoll" --version
echo "Verified app layout, metadata, arm64 binaries, and read-only CLI help/version."
