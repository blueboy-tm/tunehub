#!/bin/bash
# Build host only; never fetch a trust bundle on the device.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
PIN="$(dirname "$0")/read_runtime_pin.py"
VERSION="$(python3 -B "$PIN" mobile ios_certifi_version)"
SHA="$(python3 -B "$PIN" mobile ios_certifi_wheel_sha256)"
URL="$(python3 -B "$PIN" mobile ios_certifi_wheel_url)"
CACHE="$ROOT/app/build/ios-runtime-evaluation/certifi-$VERSION-py3-none-any.whl"
mkdir -p "$(dirname "$CACHE")"
STAGE="$(mktemp -d "$(dirname "$CACHE")/.certifi-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
check() { printf '%s  %s\n' "$SHA" "$1" | /usr/bin/shasum -a 256 -c; }
if [ ! -f "$CACHE" ]; then
  /usr/bin/curl -fL --proto '=https' --proto-redir '=https' --retry 2 "$URL" -o "$STAGE/certifi.whl"
  check "$STAGE/certifi.whl"
  mv "$STAGE/certifi.whl" "$CACHE"
fi
check "$CACHE"
