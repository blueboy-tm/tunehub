#!/bin/bash
# Build host only. No runtime download, no Gradle modification yet.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SDK="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Android/Sdk}}"
NDK="${ANDROID_NDK_HOME:-$SDK/ndk/28.2.13676358}"
TOOLS="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
PREPARED="$ROOT/app/android/.generated/python"
SOURCE="$ROOT/packages/tunehub_ytdlp/android/python_bridge.c"
READELF="$TOOLS/llvm-readelf"
test -x "$READELF"
STAGE="$(mktemp -d "$PREPARED/.bridge-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

build() {
  local abi="$1" triplet="$2"
  local prefix="$PREPARED/$abi"
  local cc="$TOOLS/${triplet}24-clang"
  local output="$STAGE/$abi/libtunehub_python.so"
  test -x "$cc"
  test "$(cat "$prefix/bridge-protocol.txt")" = embedded-v8-v1
  test -f "$prefix/include/python3.14/Python.h"
  test -f "$prefix/jniLibs/libpython3.14.so"
  mkdir -p "$(dirname "$output")"
  "$cc" -std=c11 -O2 -fPIC -fvisibility=hidden -Wall -Wextra -Werror \
    -I"$prefix/include/python3.14" -shared "$SOURCE" \
    -L"$prefix/jniLibs" -lpython3.14 -lcrypto_python -pthread -lm -llog \
    -Wl,--no-undefined -Wl,--exclude-libs,ALL -Wl,-soname,libtunehub_python.so \
    -Wl,-z,max-page-size=16384 -o "$output"
  "$READELF" -d "$output" | grep -F '[libpython3.14.so]'
  "$READELF" --dyn-syms --wide "$output" | grep -F 'Java_dev_tunehub_app_TuneHubPython_nativeSmoke'
  "$READELF" --dyn-syms --wide "$output" | grep -F 'Java_dev_tunehub_app_TuneHubPython_nativeV8Smoke'
  "$READELF" --dyn-syms --wide "$output" | grep -F 'Java_dev_tunehub_app_TuneHubPython_nativeExtract'
  "$READELF" -lW "$output" | awk '
    $1 == "LOAD" { n++; if ($NF != "0x4000" && $NF != "0x10000") bad=1; print }
    END { if (!n || bad) exit 1 }'
  echo "Built $abi JNI bridge"
}

build x86_64 x86_64-linux-android
build arm64-v8a aarch64-linux-android
for abi in x86_64 arm64-v8a; do
  mkdir -p "$PREPARED/$abi/bridge"
  mv "$STAGE/$abi/libtunehub_python.so" "$PREPARED/$abi/bridge/"
  printf 'embedded-v8-v1\n' > "$PREPARED/$abi/bridge/bridge-protocol.txt"
  ls -lh "$PREPARED/$abi/bridge/libtunehub_python.so"
done
