#!/usr/bin/env bash
set -euo pipefail

app="${1:-dist/Plimsoll.app}"
: "${DEVELOPER_ID_APPLICATION:?Set to the Developer ID Application signing identity name or SHA-1 fingerprint}"
: "${NOTARY_PROFILE:?Set to the notarytool keychain profile name (credentials stay in Keychain)}"
[[ "$(uname -s)" == Darwin ]] || { echo "signing/notarization requires macOS and Xcode tools" >&2; exit 1; }
[[ -d "$app" ]] || { echo "app bundle not found: $app" >&2; exit 1; }

for name in plimsoll PlimsollApp; do
  codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$app/Contents/MacOS/$name"
done
codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
ditto -c -k --sequesterRsrc --keepParent "$app" "${app%/*}/Plimsoll-macos-arm64.zip"
xcrun notarytool submit "${app%/*}/Plimsoll-macos-arm64.zip" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"
codesign --verify --deep --strict --verbose=2 "$app"
ditto -c -k --sequesterRsrc --keepParent "$app" "${app%/*}/Plimsoll-macos-arm64.zip"
(cd "${app%/*}" && shasum -a 256 Plimsoll-macos-arm64.zip > SHA256SUMS)
echo "Developer ID signature and notarization ticket verified for $app"
