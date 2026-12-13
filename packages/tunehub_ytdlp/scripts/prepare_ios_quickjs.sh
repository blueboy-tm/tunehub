#!/bin/bash
# Build host only; no executable JS runtime or runtime downloads on iOS.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
DEST="$ROOT/app/ios/.generated"
PIN="$(dirname "$0")/read_runtime_pin.py"
VERSION="$(python3 "$PIN" mobile quickjs_version)"
CACHE="$ROOT/app/build/ios-runtime-evaluation/quickjs-amalgam-$VERSION.zip"
SHA=6c05066a6b62b483e2ba0f83d7a16688c6958182b214bfd693529434cef84a9e
URL="https://github.com/quickjs-ng/quickjs/releases/download/v$VERSION/quickjs-amalgam.zip"
mkdir -p "$DEST" "$(dirname "$CACHE")"
STAGE="$(mktemp -d "$DEST/.quickjs-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
check() { printf '%s  %s\n' "$SHA" "$1" | /usr/bin/shasum -a 256 -c; }
if [ ! -f "$CACHE" ]; then
  /usr/bin/curl -fL --retry 2 "$URL" -o "$STAGE/archive.zip"
  check "$STAGE/archive.zip"
  mv "$STAGE/archive.zip" "$CACHE"
fi
check "$CACHE"
mkdir -p "$STAGE/src" "$STAGE/install/include"
/usr/bin/unzip -q "$CACHE" quickjs-amalgam.c quickjs.h -d "$STAGE/src"
# Evaluation-only telemetry: patch the verified amalgam in the staging directory.
# The device library is not instrumented. The cached upstream ZIP is untouched.
/usr/bin/python3 - "$STAGE/src/quickjs-amalgam.c" <<'PYPROBE'
from pathlib import Path
import sys

p = Path(sys.argv[1])
s = p.read_text()
for condition, requested in (
    ('if (unlikely(s->malloc_size + (count * size) > s->malloc_limit - 1))', 's->malloc_size + (count * size)'),
    ('if (unlikely(s->malloc_size + size > s->malloc_limit - 1))', 's->malloc_size + size'),
    ('if (s->malloc_size + size - old_size > s->malloc_limit - 1)', 's->malloc_size + size - old_size'),
):
    old = condition + '\n        return NULL;'
    assert s.count(old) == 1, condition
    new = condition + ' {\n#ifdef TUNEHUB_QJS_HEAP_PROBE\n' + (
        '        th_qjs_record_denial(s->malloc_size, ' + requested + ');\n'
        '#endif\n        return NULL;\n    }')
    s = s.replace(old, new)

# Record successful allocations as well as rejected requests. These are the
# runtime's accounted heap bytes, not the host process RSS.
for line, expected in (
    ('s->malloc_size += js_arena_usable_size(rt, ptr) + MALLOC_OVERHEAD;', 2),
    ('s->malloc_size += js_arena_usable_size(rt, ptr) - old_size;', 1),
):
    old = '    ' + line + '\n    return ptr;'
    assert s.count(old) == expected, line
    s = s.replace(old, '    ' + line + '\n#ifdef TUNEHUB_QJS_HEAP_PROBE\n'
                    '    th_qjs_record_peak(s->malloc_size);\n#endif\n    return ptr;')

prefix = r'''
#ifdef TUNEHUB_QJS_HEAP_PROBE
#include <stddef.h>
static _Thread_local size_t th_denials, th_used, th_requested, th_peak;
void THQJSHeapProbeReset(void) {
    th_denials = th_used = th_requested = th_peak = 0;
}
void THQJSHeapProbeRead(size_t *denials, size_t *used, size_t *requested) {
    *denials = th_denials; *used = th_used; *requested = th_requested;
}
size_t THQJSHeapProbePeak(void) { return th_peak; }
static void th_qjs_record_peak(size_t used) {
    if (used > th_peak) th_peak = used;
}
static void th_qjs_record_denial(size_t used, size_t requested) {
    if (th_denials++ == 0) {
        th_used = used; th_requested = requested;
    }
}
#endif
'''
p.write_text(prefix + s)
PYPROBE
cp "$STAGE/src/quickjs.h" "$STAGE/install/include/"
grep -E '^#define QJS_VERSION_(MAJOR|MINOR|PATCH) ' "$STAGE/src/quickjs.h"
for sdk in iphoneos iphonesimulator; do
  target=arm64-apple-ios15.0
  probe=()
  if [ "$sdk" = iphonesimulator ]; then
    target="$target-simulator"
    probe=(-DTUNEHUB_QJS_HEAP_PROBE=1)
  fi
  sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
  mkdir -p "$STAGE/install/$sdk"
  # The upstream amalgamation includes libc only when QJS_BUILD_LIBC is defined.
  # Keep it undefined: core JS interpreter only, no CLI or OS bindings.
  xcrun --sdk "$sdk" clang -target "$target" -isysroot "$sysroot" \
    -std=gnu11 -D_GNU_SOURCE -O2 -fvisibility=hidden ${probe[@]+"${probe[@]}"} \
    -c "$STAGE/src/quickjs-amalgam.c" -o "$STAGE/$sdk.o"
  xcrun --sdk "$sdk" libtool -static -o "$STAGE/install/$sdk/libqjs.a" "$STAGE/$sdk.o"
  xcrun vtool -show-build "$STAGE/$sdk.o"
  ls -lh "$STAGE/install/$sdk/libqjs.a"
done
rm -rf "$DEST/quickjs"
mv "$STAGE/install" "$DEST/quickjs"
