#!/usr/bin/env bash
set -euo pipefail

usage() { echo "usage: $0 [--output DIR] [--version VERSION] [--build-number NUMBER] [--ad-hoc-sign]" >&2; exit 2; }
out="${PLIMSOLL_OUTPUT_DIR:-dist}"
version="${PLIMSOLL_VERSION:-0.1.0}"
build_number="${PLIMSOLL_BUILD_NUMBER:-1}"
ad_hoc=0
while (($#)); do
  case "$1" in
    --output) (($# >= 2)) || usage; out="$2"; shift 2 ;;
    --version) (($# >= 2)) || usage; version="$2"; shift 2 ;;
    --build-number) (($# >= 2)) || usage; build_number="$2"; shift 2 ;;
    --ad-hoc-sign) ad_hoc=1; shift ;;
    *) usage ;;
  esac
done

[[ "$(uname -s)" == Darwin ]] || { echo "macOS packaging requires macOS and Xcode tools" >&2; exit 1; }
[[ "$(uname -m)" == arm64 ]] || { echo "run on Apple Silicon to produce the supported arm64 artifact" >&2; exit 1; }
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.-]+)?$ ]] || { echo "invalid version: $version" >&2; exit 2; }
[[ "$build_number" =~ ^[0-9]+$ ]] || { echo "build number must be numeric" >&2; exit 2; }

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
swift package describe --type json | python3 -c 'import json,sys; p=json.load(sys.stdin); names={x["name"] for x in p.get("products",[])}; required={"PlimsollApp","plimsoll"}; missing=required-names; print("missing SwiftPM products: " + ", ".join(sorted(missing)), file=sys.stderr) if missing else None; sys.exit(bool(missing))'
swift build -c release --arch arm64 --product PlimsollApp
swift build -c release --arch arm64 --product plimsoll
bin="$(swift build -c release --arch arm64 --show-bin-path)"
app_exec="$bin/PlimsollApp"
cli_exec="$bin/plimsoll"
[[ -x "$app_exec" ]] || { echo "missing executable: $app_exec" >&2; exit 1; }
[[ -x "$cli_exec" ]] || { echo "missing executable: $cli_exec" >&2; exit 1; }

mkdir -p "$out"
app="$out/Plimsoll.app"
archive="$out/Plimsoll-macos-arm64.zip"
checksums="$out/SHA256SUMS"
for path in "$app" "$archive" "$checksums"; do
  if [[ -e "$path" ]]; then
    echo "refusing to overwrite existing output: $path" >&2
    exit 1
  fi
done
mkdir -p "$app/Contents/MacOS"
install -m 755 "$app_exec" "$app/Contents/MacOS/PlimsollApp"
install -m 755 "$cli_exec" "$app/Contents/MacOS/plimsoll"
sed -e "s/@@VERSION@@/$version/g" -e "s/@@BUILD_NUMBER@@/$build_number/g" \
  packaging/Info.plist > "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Print :LSUIElement' "$app/Contents/Info.plist" | grep -Fx true >/dev/null
for binary in "$app/Contents/MacOS/PlimsollApp" "$app/Contents/MacOS/plimsoll"; do
  archs="$(lipo -archs "$binary")"
  [[ "$archs" == arm64 ]] || { echo "unexpected architectures for $binary: $archs" >&2; exit 1; }
done
if ((ad_hoc)); then
  codesign --force --deep --sign - "$app"
fi

ditto -c -k --sequesterRsrc --keepParent "$app" "$archive"
(cd "$out" && shasum -a 256 "${archive##*/}" > "${checksums##*/}")
echo "App bundle: $app"
echo "Bundled CLI: $app/Contents/MacOS/plimsoll"
echo "ZIP: $archive"
cat "$checksums"
