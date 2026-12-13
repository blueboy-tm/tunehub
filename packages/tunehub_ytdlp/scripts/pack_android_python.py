"""Build-host deterministic runtime ZIP; never modify the input prefix."""
import hashlib
import os
import shutil
import sys
import zipfile
from pathlib import Path

prefix, assets = map(Path, sys.argv[1:])
stdlib = prefix / 'lib' / 'python3.14'
archive = assets / 'runtime.zip'
trim_mode = os.environ.get('TUNEHUB_ANDROID_PYTHON_TRIM', '1')
if trim_mode not in {'0', '1'}:
    raise SystemExit('TUNEHUB_ANDROID_PYTHON_TRIM must be 0 or 1')
# Match the conservative iOS trim; never match nested package names.
excluded = {'test', 'idlelib', 'turtledemo', 'ensurepip'} if trim_mode == '1' else set()
removed_files = 0
removed_bytes = 0
with zipfile.ZipFile(archive, 'w', compression=zipfile.ZIP_DEFLATED) as z:
    for path in sorted(stdlib.rglob('*')):
        relative = path.relative_to(prefix)
        if not path.is_file() or '__pycache__' in relative.parts or path.suffix == '.pyc':
            continue
        if path.relative_to(stdlib).parts[0] in excluded:
            removed_files += 1
            removed_bytes += path.stat().st_size
            continue
        # Fixed timestamps make the archive independent of the build host clock.
        entry = zipfile.ZipInfo(relative.as_posix(), (1980, 1, 1, 0, 0, 0))
        entry.compress_type = zipfile.ZIP_DEFLATED
        entry.external_attr = 0o100644 << 16
        with path.open('rb') as source, z.open(entry, 'w') as dest:
            shutil.copyfileobj(source, dest)
with zipfile.ZipFile(archive) as z:
    bad = z.testzip()
    if bad is not None:
        raise SystemExit(f'Corrupt runtime entry: {bad}')
    names = set(z.namelist())
    if any(name.split('/')[2] in excluded for name in names):
        raise SystemExit('Excluded stdlib directory survived packaging')
    if 'lib/python3.14/encodings/__init__.py' not in names:
        raise SystemExit("Missing runtime entry: " + 'lib/python3.14/encodings/__init__.py')
    if 'lib/python3.14/site-packages/yt_dlp/__init__.py' not in names:
        raise SystemExit("Missing runtime entry: " + 'lib/python3.14/site-packages/yt_dlp/__init__.py')
    if 'lib/python3.14/site-packages/tunehub_soundcloud_smoke.py' not in names:
        raise SystemExit("Missing runtime entry: " + 'lib/python3.14/site-packages/tunehub_soundcloud_smoke.py')
    if 'lib/python3.14/site-packages/tunehub_quickjs_smoke.py' not in names:
        raise SystemExit("Missing runtime entry: " + 'lib/python3.14/site-packages/tunehub_quickjs_smoke.py')
    if 'lib/python3.14/site-packages/yt_dlp_ejs/__init__.py' not in names:
        raise SystemExit("Missing runtime entry: " + 'lib/python3.14/site-packages/yt_dlp_ejs/__init__.py')
    if 'lib/python3.14/site-packages/yt_dlp_ejs-0.9.0.dist-info/METADATA' not in names:
        raise SystemExit("Missing runtime entry: " + 'lib/python3.14/site-packages/yt_dlp_ejs-0.9.0.dist-info/METADATA')
    if 'lib/python3.14/site-packages/tunehub_embedded_extract.py' not in names:
        raise SystemExit("Missing runtime entry: " + 'lib/python3.14/site-packages/tunehub_embedded_extract.py')
    if 'lib/python3.14/site-packages/tunehub_ejs_smoke.py' not in names:
        raise SystemExit("Missing runtime entry: " + 'lib/python3.14/site-packages/tunehub_ejs_smoke.py')
    if 'lib/python3.14/site-packages/tunehub_ytdlp_licenses/QUICKJS-LICENSE.txt' not in names:
        raise SystemExit("Missing runtime entry: " + 'lib/python3.14/site-packages/tunehub_ytdlp_licenses/QUICKJS-LICENSE.txt')
with archive.open('rb') as f:
    digest = hashlib.file_digest(f, 'sha256').hexdigest()
(assets / 'runtime.sha256').write_text(digest + '\n', encoding='ascii')
print(f'Stdlib trim={trim_mode}: excluded {removed_files:,} files / {removed_bytes:,} uncompressed bytes')
print(f'{archive.name}: {archive.stat().st_size:,} bytes, SHA-256 {digest}')
