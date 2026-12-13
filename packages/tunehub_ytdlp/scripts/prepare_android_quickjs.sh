#!/bin/bash
# Build host only: QuickJS-NG core, no CLI or libc/OS modules.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SDK="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Android/Sdk}}"
NDK="${ANDROID_NDK_HOME:-$SDK/ndk/28.2.13676358}"
TOOLS="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
GENERATED="$ROOT/app/android/.generated"
PIN="$(dirname "$0")/read_runtime_pin.py"
VERSION="$(python3 "$PIN" mobile quickjs_version)"
CACHE="$GENERATED/python-downloads/quickjs-amalgam-$VERSION.zip"
SHA=6c05066a6b62b483e2ba0f83d7a16688c6958182b214bfd693529434cef84a9e
URL="https://github.com/quickjs-ng/quickjs/releases/download/v$VERSION/quickjs-amalgam.zip"
mkdir -p "$(dirname "$CACHE")"
STAGE="$(mktemp -d "$GENERATED/.quickjs-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
check() { printf '%s  %s\n' "$SHA" "$1" | sha256sum -c; }
if [ ! -f "$CACHE" ]; then
  curl -fL --retry 3 "$URL" -o "$STAGE/archive.zip"
  check "$STAGE/archive.zip"
  mv "$STAGE/archive.zip" "$CACHE"
fi
check "$CACHE"
mkdir -p "$STAGE/src" "$STAGE/install/include"
unzip -q "$CACHE" quickjs-amalgam.c quickjs.h -d "$STAGE/src"
cp "$STAGE/src/quickjs.h" "$STAGE/install/include/"
grep -E '^#define QJS_VERSION_(MAJOR|MINOR|PATCH) ' "$STAGE/src/quickjs.h"
# Optional measurement build; default remains uninstrumented.
PROBE="${TUNEHUB_QJS_HEAP_PROBE:-0}"
case "$PROBE" in
  0|1) ;;
  *) echo "TUNEHUB_QJS_HEAP_PROBE must be 0 or 1" >&2; exit 1 ;;
esac
printf '%s\n' "$PROBE" > "$STAGE/install/heap-probe-mode"
if [[ "$PROBE" == 1 ]]; then
  python3 - "$STAGE/src/quickjs-amalgam.c" <<'PYPROBE'
from pathlib import Path
import sys
p = Path(sys.argv[1])
s = p.read_text()
# Pinned v0.18.0 default allocator: calloc, malloc, realloc.
# Fail closed if the upstream source no longer matches the expected anchors.
for line, expected in (
    ('s->malloc_size += js_arena_usable_size(rt, ptr) + MALLOC_OVERHEAD;', 2),
    ('s->malloc_size += js_arena_usable_size(rt, ptr) - old_size;', 1),
):
    old = '    ' + line + '\n    return ptr;'
    if s.count(old) != expected:
        raise SystemExit('QuickJS heap probe anchor mismatch: ' + line)
    s = s.replace(old, '    ' + line + '\n    th_record_peak(s->malloc_size);\n    return ptr;')
p.write_text(r"""
#include <stddef.h>
static _Thread_local size_t th_heap_peak;
void th_android_qjs_peak_reset(void) { th_heap_peak = 0; }
size_t th_android_qjs_peak_read(void) { return th_heap_peak; }
static void th_record_peak(size_t used) {
    if (used > th_heap_peak) th_heap_peak = used;
}
""" + s)
PYPROBE
fi
build() {
  local abi="$1" triplet="$2"
  mkdir -p "$STAGE/install/$abi"
  "$TOOLS/${triplet}24-clang" -std=gnu11 -D_GNU_SOURCE -O2 -fPIC \
    -fvisibility=hidden -c "$STAGE/src/quickjs-amalgam.c" -o "$STAGE/$abi.o"
  "$TOOLS/llvm-ar" rcs "$STAGE/install/$abi/libqjs.a" "$STAGE/$abi.o"
  "$TOOLS/llvm-readelf" -h "$STAGE/$abi.o" | grep Machine
  ls -lh "$STAGE/install/$abi/libqjs.a"
}
build x86_64 x86_64-linux-android
build arm64-v8a aarch64-linux-android
rm -rf "$GENERATED/quickjs"
mv "$STAGE/install" "$GENERATED/quickjs"
