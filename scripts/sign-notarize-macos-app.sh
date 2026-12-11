#!/usr/bin/env bash
set -euo pipefail

app="${1:-dist/Plimsoll.app}"
output="${2:-dist/signed}"
: "${DEVELOPER_ID_APPLICATION:?Set to the Developer ID Application signing identity name or SHA-1 fingerprint}"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  notary_options=(--keychain-profile "$NOTARY_PROFILE")
else
  : "${NOTARY_KEY_PATH:?Set NOTARY_PROFILE or a notary API key path}"
  : "${NOTARY_KEY_ID:?Set the notary API key ID}"
  : "${NOTARY_ISSUER:?Set the notary API issuer UUID}"
  [[ -f "$NOTARY_KEY_PATH" ]] || { echo "notary API key file not found" >&2; exit 1; }
  notary_options=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
fi
[[ "$(uname -s)" == Darwin ]] || { echo "signing/notarization requires macOS and Xcode tools" >&2; exit 1; }
[[ -d "$app" ]] || { echo "app bundle not found: $app" >&2; exit 1; }
[[ ! -e "$output" && ! -L "$output" ]] || { echo "output already exists: $output" >&2; exit 1; }

parent="$(dirname "$output")"
[[ -d "$parent" ]] || { echo "output parent not found: $parent" >&2; exit 1; }
stage="$(mktemp -d "$parent/.plimsoll-signing.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT

signed_app="$stage/Plimsoll.app"
submission="$stage/submission.zip"
archive="$stage/Plimsoll-macos-arm64.zip"
ditto "$app" "$signed_app"
for name in plimsoll PlimsollApp; do
  codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$signed_app/Contents/MacOS/$name"
done
codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$signed_app"
codesign --verify --deep --strict --verbose=2 "$signed_app"
ditto -c -k --sequesterRsrc --keepParent "$signed_app" "$submission"
xcrun notarytool submit "$submission" "${notary_options[@]}" --wait --output-format json > "$stage/notary-result.json"
python3 - "$stage/notary-result.json" <<'PYNOTARY'
import json, sys
with open(sys.argv[1]) as response:
    result = json.load(response)
if result.get("status") != "Accepted":
    raise SystemExit(f'Notarization was not accepted (submission {result.get("id", "unknown")}).')
PYNOTARY
xcrun stapler staple "$signed_app"
xcrun stapler validate "$signed_app"
codesign --verify --deep --strict --verbose=2 "$signed_app"
spctl --assess --type execute --verbose=2 "$signed_app"
ditto -c -k --sequesterRsrc --keepParent "$signed_app" "$archive"
(cd "$stage" && shasum -a 256 Plimsoll-macos-arm64.zip > SHA256SUMS)
mkdir "$output"
mv "$signed_app" "$archive" "$stage/SHA256SUMS" "$output"
echo "Developer ID signature and notarization ticket verified for $output/Plimsoll.app"
