#!/bin/bash
# Build host only. No runtime download, no Gradle modification yet.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SDK="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Android/Sdk}}"
NDK="${ANDROID_NDK_HOME:-$SDK/ndk/28.2.13676358}"
TOOLS="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
PREPARED="$ROOT/app/android/.generated/python"
SOURCE="$ROOT/packages/tunehub_ytdlp/android/python_bridge.c"
QUICKJS="$ROOT/app/android/.generated/quickjs"
READELF="$TOOLS/llvm-readelf"
# Match the mode of the prepared static library, not the caller's environment.
PROBE=0
if [[ -f "$QUICKJS/heap-probe-mode" ]]; then
  PROBE="$(cat "$QUICKJS/heap-probe-mode")"
fi
case "$PROBE" in 0|1) ;; *) echo "Invalid QuickJS probe mode" >&2; exit 1 ;; esac
PROBE_FLAGS=()
if [[ "$PROBE" == 1 ]]; then
  PROBE_FLAGS=(-DTUNEHUB_QJS_HEAP_PROBE=1)
fi
echo "QuickJS heap probe: $PROBE"
test -x "$READELF"
STAGE="$(mktemp -d "$PREPARED/.bridge-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

build() {
  local abi="$1" triplet="$2"
  local prefix="$PREPARED/$abi"
  local cc="$TOOLS/${triplet}24-clang"
  local output="$STAGE/$abi/libtunehub_python.so"
  test -x "$cc"
  test -f "$prefix/include/python3.14/Python.h"
  test -f "$prefix/jniLibs/libpython3.14.so"
  test -f "$QUICKJS/include/quickjs.h"
  test -f "$QUICKJS/$abi/libqjs.a"
  mkdir -p "$(dirname "$output")"
  "$cc" -std=c11 -O2 -fPIC -fvisibility=hidden -Wall -Wextra -Werror \
    -I"$prefix/include/python3.14" -isystem "$QUICKJS/include" -shared "$SOURCE" \
    "$QUICKJS/$abi/libqjs.a" -L"$prefix/jniLibs" -lpython3.14 -lcrypto_python -pthread -lm -llog \
    -Wl,--no-undefined -Wl,--exclude-libs,ALL -Wl,-soname,libtunehub_python.so \
    -Wl,-z,max-page-size=16384 "${PROBE_FLAGS[@]}" -o "$output"
  "$READELF" -d "$output" | grep -F '[libpython3.14.so]'
  "$READELF" --dyn-syms --wide "$output" | grep -F 'Java_dev_tunehub_app_TuneHubPython_nativeSmoke'
  "$READELF" --dyn-syms --wide "$output" | grep -F 'Java_dev_tunehub_app_TuneHubPython_nativeQuickjsSmoke'
  "$READELF" --dyn-syms --wide "$output" | grep -F 'Java_dev_tunehub_app_TuneHubPython_nativePythonQuickjsSmoke'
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
  ls -lh "$PREPARED/$abi/bridge/libtunehub_python.so"
done
