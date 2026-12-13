#!/bin/bash
# Build host only. No dependency downloads on the device.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
DEST="$ROOT/app/ios/.generated"
PIN="$(dirname "$0")/read_runtime_pin.py"
VERSION="$(python3 "$PIN" yt_dlp_version)"
CACHE="$ROOT/app/build/ios-runtime-evaluation/yt-dlp-$VERSION.tar.gz"
SHA=cab73de8438ec1e56bd7bc50d7924e56cce46a75927cd58c5ea9ca8ad0676e4f
URL="https://github.com/yt-dlp/yt-dlp/releases/download/$VERSION/yt-dlp.tar.gz"
mkdir -p "$DEST" "$(dirname "$CACHE")"
STAGE="$(mktemp -d "$DEST/.ytdlp-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
check() { printf '%s  %s\n' "$SHA" "$1" | /usr/bin/shasum -a 256 -c; }
if [ ! -f "$CACHE" ]; then
  /usr/bin/curl -fL --retry 2 "$URL" -o "$STAGE/archive.tar.gz"
  check "$STAGE/archive.tar.gz"
  mv "$STAGE/archive.tar.gz" "$CACHE"
fi
check "$CACHE"
/usr/bin/tar -xzf "$CACHE" -C "$STAGE"
SRC="$STAGE/yt-dlp"
test -f "$SRC/yt_dlp/__init__.py"
test -f "$SRC/LICENSE"
grep -F "__version__ = '$VERSION'" "$SRC/yt_dlp/version.py"
mkdir "$STAGE/install"
mv "$SRC/yt_dlp" "$STAGE/install/"
cp "$SRC/LICENSE" "$STAGE/install/LICENSE"
if [ -f "$SRC/THIRD_PARTY_LICENSES.txt" ]; then
  cp "$SRC/THIRD_PARTY_LICENSES.txt" "$STAGE/install/"
fi
rm -rf "$DEST/yt-dlp"
mv "$STAGE/install" "$DEST/yt-dlp"
