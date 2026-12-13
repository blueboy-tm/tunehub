#!/bin/bash
# Build host only: the pinned EJS wheel is pure Python and bundled before signing.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
DEST="$ROOT/app/ios/.generated"
PIN="$(dirname "$0")/read_runtime_pin.py"
VERSION="$(python3 "$PIN" ejs_version)"
WHEEL="yt_dlp_ejs-$VERSION-py3-none-any.whl"
CACHE="$ROOT/app/build/ios-runtime-evaluation/$WHEEL"
SHA="$(python3 "$PIN" mobile ejs_wheel_sha256)"
URL="https://github.com/yt-dlp/ejs/releases/download/$VERSION/$WHEEL"
mkdir -p "$DEST" "$(dirname "$CACHE")"
STAGE="$(mktemp -d "$DEST/.ejs-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
check() { printf '%s  %s\n' "$SHA" "$1" | /usr/bin/shasum -a 256 -c; }
if [ ! -f "$CACHE" ]; then
  /usr/bin/curl -fL --retry 2 "$URL" -o "$STAGE/$WHEEL"
  check "$STAGE/$WHEEL"
  mv "$STAGE/$WHEEL" "$CACHE"
fi
check "$CACHE"
mkdir "$STAGE/install"
/usr/bin/unzip -q "$CACHE" -d "$STAGE/install"
test -f "$STAGE/install/yt_dlp_ejs/__init__.py"
test -f "$STAGE/install/yt_dlp_ejs-$VERSION.dist-info/METADATA"
grep -Fx "Version: $VERSION" "$STAGE/install/yt_dlp_ejs-$VERSION.dist-info/METADATA"
rm -rf "$DEST/ejs"
mv "$STAGE/install" "$DEST/ejs"
