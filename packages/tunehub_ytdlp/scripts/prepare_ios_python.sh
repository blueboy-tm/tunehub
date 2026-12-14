#!/bin/bash
# Build-host only. Pin upstream bytes; never fetch code at app runtime.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
DEST="$ROOT/app/ios/.generated"
CACHE="$ROOT/app/build/ios-runtime-evaluation/python-ios.tar.gz"
SHA=703ff822529f46edcbcd8b88096b2544f6990f3109ad38b4b4b61bb489a7c1ee
PIN="$(dirname "$0")/read_runtime_pin.py"
RELEASE="$(python3 "$PIN" mobile ios_python_release)"
ASSET="$(python3 "$PIN" mobile ios_python_asset)"
URL="https://github.com/beeware/Python-Apple-support/releases/download/$RELEASE/$ASSET"
mkdir -p "$DEST" "$(dirname "$CACHE")"
STAGE="$(mktemp -d "$DEST/.python-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
check() { printf '%s  %s\n' "$SHA" "$1" | /usr/bin/shasum -a 256 -c; }
if [ ! -f "$CACHE" ]; then
  /usr/bin/curl -fL --retry 2 "$URL" -o "$STAGE/archive.tar.gz"
  check "$STAGE/archive.tar.gz"
  mv "$STAGE/archive.tar.gz" "$CACHE"
fi
check "$CACHE"
# Extract only the pinned, trusted upstream archive into a new staging tree.
/usr/bin/tar -xzf "$CACHE" -C "$STAGE"
for slice in ios-arm64 ios-arm64_x86_64-simulator; do
  test -f "$STAGE/Python.xcframework/$slice/Python.framework/Python"
done
test -f "$STAGE/Python.xcframework/build/utils.sh"
test -d "$STAGE/Python.xcframework/lib/python3.14"
rm -rf "$DEST/Python.xcframework"
mv "$STAGE/Python.xcframework" "$DEST/Python.xcframework"
cp "$STAGE/VERSIONS" "$DEST/python-VERSIONS"
cat "$DEST/python-VERSIONS"

# Prepare the pinned trust bundle as part of the normal iOS Python setup.
/bin/bash "$(dirname "$0")/prepare_ios_certifi.sh"
