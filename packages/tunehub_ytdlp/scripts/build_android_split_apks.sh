#!/bin/bash
# Build one target at a time so ordinary APK assets are ABI-specific.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT/app"
mkdir -p build
STAGE="$(mktemp -d "$PWD/build/.tunehub-abi-apks.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
OUTPUT="$PWD/build/tunehub-abi-apks"

build_one() {
  local platform="$1" abi="$2"
  local apk="build/app/outputs/flutter-apk/app-$abi-release.apk"
  # Avoid mistaking a stale Flutter artifact for the new output.
  rm -f "$apk"
  flutter build apk --release --split-per-abi --target-platform "$platform"
  test -f "$apk"
  cp "$apk" "$STAGE/"
  python3 - "$STAGE/app-$abi-release.apk" "$abi" <<'PY'
import hashlib
import io
import struct
import sys
import zipfile
from pathlib import Path

apk = Path(sys.argv[1])
abi = sys.argv[2]
asset = f'assets/python/{abi}/'
required_libraries = {
    'libpython3.14.so', 'libcrypto_python.so', 'libssl_python.so',
    'libsqlite3_python.so', 'libtunehub_python.so',
}
with zipfile.ZipFile(apk) as z:
    names = [n for n in z.namelist() if not n.endswith('/')]
    runtime = [n for n in names if n.startswith('assets/python/')]
    if sorted(runtime) != sorted([asset + 'runtime.zip', asset + 'runtime.sha256']):
        raise SystemExit(f'{apk.name}: unexpected Python runtime assets: {runtime}')
    native_abis = {n.split('/')[1] for n in names if n.startswith('lib/') and n.endswith('.so')}
    if native_abis != {abi}:
        raise SystemExit(f'{apk.name}: unexpected native ABIs: {native_abis}')
    missing = {f'lib/{abi}/{name}' for name in required_libraries} - set(names)
    if missing:
        raise SystemExit(f'{apk.name}: missing Python libraries: {sorted(missing)}')
    javet = f'lib/{abi}/libjavet-v8-android.v.6.0.2.so'
    if javet not in names:
        raise SystemExit(f'{apk.name}: missing pinned V8 native library')
    if any('quickjs' in n.lower() or 'libqjs' in n.lower() for n in names if n.endswith('.so')):
        raise SystemExit(f'{apk.name}: legacy JS native library')
    with z.open(javet) as native:
        header = native.read(64)
        if header[:6] != b'\x7fELF\x02\x01':
            raise SystemExit(f'{apk.name}: invalid V8 ELF')
        phoff = struct.unpack_from('<Q', header, 32)[0]
        phsize, phnum = struct.unpack_from('<HH', header, 54)
        if phsize != 56 or phnum == 0 or phnum > 1024:
            raise SystemExit(f'{apk.name}: invalid V8 program headers')
        native.seek(phoff)
        loads = [struct.unpack('<IIQQQQQQ', native.read(phsize)) for _ in range(phnum)]
        if not any(p[0] == 1 for p in loads) or any(p[0] == 1 and p[-1] < 16384 for p in loads):
            raise SystemExit(f'{apk.name}: V8 ELF is not 16 KiB aligned')
    with zipfile.ZipFile(io.BytesIO(z.read(asset + 'runtime.zip'))) as runtime_zip:
        runtime_names = runtime_zip.namelist()
        if not any(n.endswith('/tunehub_v8_smoke.py') for n in runtime_names):
            raise SystemExit(f'{apk.name}: stale runtime ZIP')
        if any(n.endswith(('/tunehub_quickjs_smoke.py', '/QUICKJS-LICENSE.txt')) for n in runtime_names):
            raise SystemExit(f'{apk.name}: legacy Android runtime ZIP')
    with z.open(asset + 'runtime.zip') as stream:
        actual = hashlib.file_digest(stream, 'sha256').hexdigest()
    if actual != z.read(asset + 'runtime.sha256').decode('ascii').strip():
        raise SystemExit(f'{apk.name}: Python runtime checksum mismatch')
    bad = z.testzip()
    if bad is not None:
        raise SystemExit(f'{apk.name}: corrupt ZIP entry: {bad}')
    print(f'ABI PACKAGING PASS {abi}: {apk.stat().st_size:,} bytes; runtime SHA-256 {actual}')
PY
}

build_one android-arm64 arm64-v8a
build_one android-x64 x86_64
# Preserve the first ABI even if the second Flutter invocation replaces its output.
mkdir -p "$OUTPUT"
mv "$STAGE/"*.apk "$OUTPUT/"
ls -lh "$OUTPUT/"*.apk
