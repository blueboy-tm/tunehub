#!/bin/bash
# Build host only: never download runtime dependencies from the Android app.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
GENERATED="$ROOT/app/android/.generated"
CACHE="$GENERATED/python-downloads"
EVAL="$ROOT/app/build/android-runtime-evaluation"
PIN="$(dirname "$0")/read_runtime_pin.py"
VERSION="$(python3 "$PIN" mobile python_version)"
mkdir -p "$CACHE"
STAGE="$(mktemp -d "$GENERATED/.python-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

check() { printf '%s  %s\n' "$1" "$2" | sha256sum -c; }
# The same unmodified, pinned source distribution used by iOS.
YTDLP_VERSION="$(python3 "$PIN" yt_dlp_version)"
YTDLP_SHA=cab73de8438ec1e56bd7bc50d7924e56cce46a75927cd58c5ea9ca8ad0676e4f
YTDLP_ARCHIVE="$CACHE/yt-dlp-$YTDLP_VERSION.tar.gz"
if [ ! -f "$YTDLP_ARCHIVE" ]; then
  curl -fL --retry 3 \
    "https://github.com/yt-dlp/yt-dlp/releases/download/$YTDLP_VERSION/yt-dlp.tar.gz" \
    -o "$STAGE/yt-dlp.tar.gz"
  check "$YTDLP_SHA" "$STAGE/yt-dlp.tar.gz"
  mv "$STAGE/yt-dlp.tar.gz" "$YTDLP_ARCHIVE"
fi
check "$YTDLP_SHA" "$YTDLP_ARCHIVE"
tar -xzf "$YTDLP_ARCHIVE" -C "$STAGE"
YTDLP="$STAGE/yt-dlp"
test -f "$YTDLP/yt_dlp/__init__.py"
test -f "$YTDLP/LICENSE"
grep -F "__version__ = '$YTDLP_VERSION'" "$YTDLP/yt_dlp/version.py"
# Pure-Python EJS wheel, pinned to the same bytes as iOS. No runtime fetch.
EJS_VERSION="$(python3 "$PIN" ejs_version)"
EJS_WHEEL="yt_dlp_ejs-$EJS_VERSION-py3-none-any.whl"
EJS_SHA=26645e3c6ef8cf9fe1ecd99fbbc56c4e2571ee00d0e405bf042b8ceeed55659b
if [ ! -f "$CACHE/$EJS_WHEEL" ]; then
  curl -fL --retry 3 \
    "https://github.com/yt-dlp/ejs/releases/download/$EJS_VERSION/$EJS_WHEEL" \
    -o "$STAGE/$EJS_WHEEL"
  check "$EJS_SHA" "$STAGE/$EJS_WHEEL"
  mv "$STAGE/$EJS_WHEEL" "$CACHE/$EJS_WHEEL"
fi
check "$EJS_SHA" "$CACHE/$EJS_WHEEL"
mkdir "$STAGE/ejs"
python3 -m zipfile -e "$CACHE/$EJS_WHEEL" "$STAGE/ejs"
test -f "$STAGE/ejs/yt_dlp_ejs/__init__.py"
test -f "$STAGE/ejs/yt_dlp_ejs-$EJS_VERSION.dist-info/METADATA"
grep -Fx "Version: $EJS_VERSION" "$STAGE/ejs/yt_dlp_ejs-$EJS_VERSION.dist-info/METADATA"
prepare() {
  local abi="$1" triplet="$2" sha="$3"
  local archive="$CACHE/python-$abi.tar.gz"
  local source="$STAGE/source-$abi" output="$STAGE/python/$abi"
  if [ ! -f "$archive" ]; then
    if [ -f "$EVAL/python-$abi.tar.gz" ]; then
      cp "$EVAL/python-$abi.tar.gz" "$STAGE/download.tar.gz"
    else
      curl -fL --retry 3 \
        "https://www.python.org/ftp/python/$VERSION/python-$VERSION-$triplet.tar.gz" \
        -o "$STAGE/download.tar.gz"
    fi
    check "$sha" "$STAGE/download.tar.gz"
    mv "$STAGE/download.tar.gz" "$archive"
  fi
  check "$sha" "$archive"
  mkdir -p "$source" "$output/include" "$output/jniLibs" "$output/assets/python/$abi"
  tar -xzf "$archive" -C "$source"
  local prefix="$source/prefix"
  test -f "$prefix/include/python3.14/Python.h"
  test -f "$prefix/lib/python3.14/encodings/__init__.py"
  test -f "$prefix/lib/python3.14/lib-dynload/_ssl.cpython-314-$triplet.so"
  cp -R "$prefix/include/python3.14" "$output/include/"
  # Match the official testbed's versioned CPython and renamed dependencies.
  for lib in libpython3.14.so libcrypto_python.so libssl_python.so libsqlite3_python.so; do
    test -f "$prefix/lib/$lib"
    cp -L "$prefix/lib/$lib" "$output/jniLibs/$lib"
  done
  # Bundle original yt-dlp and the fixed metadata-only smoke fixture.
  local site="$prefix/lib/python3.14/site-packages"
  mkdir -p "$site/tunehub_ytdlp_licenses"
  cp -R "$YTDLP/yt_dlp" "$site/"
  cp "$YTDLP/LICENSE" "$site/tunehub_ytdlp_licenses/"
  if [ -f "$YTDLP/THIRD_PARTY_LICENSES.txt" ]; then
    cp "$YTDLP/THIRD_PARTY_LICENSES.txt" "$site/tunehub_ytdlp_licenses/"
  fi
  cp "$ROOT/packages/tunehub_ytdlp/ios/soundcloud_smoke.py" "$site/tunehub_soundcloud_smoke.py"
  cp "$ROOT/packages/tunehub_ytdlp/ios/quickjs_smoke.py" "$site/tunehub_quickjs_smoke.py"
  cp "$ROOT/packages/tunehub_ytdlp/ios/QUICKJS-LICENSE.txt" "$site/tunehub_ytdlp_licenses/"
  cp -R "$STAGE/ejs/." "$site/"
  # Reuse the pinned iOS transport and sanitized EJS smoke fixture unchanged.
  cp "$ROOT/packages/tunehub_ytdlp/ios/embedded_extract.py" "$site/tunehub_embedded_extract.py"
  cp "$ROOT/packages/tunehub_ytdlp/ios/ejs_smoke.py" "$site/tunehub_ejs_smoke.py"
  # A single ZIP avoids AAPT's asset-name filters and .gz transformation.
  # Preserve ABI-specific lib-dynload and sysconfig data in separate ZIPs.
  python3 "$ROOT/packages/tunehub_ytdlp/scripts/pack_android_python.py" \
    "$prefix" "$output/assets/python/$abi"
  printf '%s\n' "$VERSION" > "$output/version.txt"
  echo "Prepared $abi ($VERSION)"
}

prepare x86_64 x86_64-linux-android 6ebda1fc3f28efc5861cad397254e8ce5d81ba4f83a3cb6a0c124c3826a0e14c
prepare arm64-v8a aarch64-linux-android 423c80b957330cf0ebb92b9b20f2294c292144a441bdb0ceb8c69d14928e569b
# Publish only after both architectures have passed preparation.
rm -rf "$GENERATED/python"
mv "$STAGE/python" "$GENERATED/python"
du -sh "$GENERATED/python/"*
