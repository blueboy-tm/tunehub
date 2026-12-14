"""Install only the exact pinned certifi wheel into the staged signed app."""
import hashlib
import io
from pathlib import Path
import shutil
import ssl
import stat
import sys
import tempfile
import zipfile


def install(wheel, expected, version, site):
    # Bound the wheel, read once, and verify the very bytes being extracted.
    with Path(wheel).open('rb') as stream:
        raw = stream.read(1024 * 1024 + 1)
    if len(raw) > 1024 * 1024 or hashlib.sha256(raw).hexdigest() != expected:
        raise ValueError('certifi wheel SHA-256 mismatch or size limit')
    site = Path(site)
    site.mkdir(parents=True, exist_ok=True)
    metadata = f'certifi-{version}.dist-info'
    with tempfile.TemporaryDirectory(prefix='.certifi-', dir=site) as stage:
        stage = Path(stage)
        with zipfile.ZipFile(io.BytesIO(raw)) as archive:
            seen = set()
            total = 0
            for info in archive.infolist():
                name = info.filename
                parts = name.split('/')
                if (len(parts) < 2 or parts[0] not in ('certifi', metadata)
                        or any(part in ('', '.', '..') for part in parts)
                        or '\\' in name or name.casefold() in seen
                        or stat.S_ISLNK(info.external_attr >> 16)
                        or info.is_dir()):
                    raise ValueError('unexpected certifi wheel member')
                seen.add(name.casefold())
                total += info.file_size
                if total > 2 * 1024 * 1024:
                    raise ValueError('certifi unpacked size limit')
                target = stage.joinpath(*parts)
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(archive.read(info))
        for name in ('__init__.py', 'core.py', 'cacert.pem'):
            if not (stage / 'certifi' / name).is_file():
                raise ValueError('missing certifi package member')
        if f'Version: {version}' not in (stage / metadata / 'METADATA').read_text().splitlines():
            raise ValueError('certifi version mismatch')
        if not any(p.is_file() for p in (stage / metadata).rglob('LICENSE*')):
            raise ValueError('missing certifi license')
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.load_verify_locations(cafile=str(stage / 'certifi/cacert.pem'))
        if not context.cert_store_stats()['x509_ca']:
            raise ValueError('empty certifi CA bundle')
        # Remove only certifi-owned paths in the staged app, including stale
        # dist-info from a prior pin. Do not mutate prepared runtime sources.
        for old in [site / 'certifi', *site.glob('certifi-*.dist-info')]:
            if old.is_symlink() or old.is_file():
                old.unlink()
            elif old.is_dir():
                shutil.rmtree(old)
        shutil.move(str(stage / 'certifi'), site / 'certifi')
        shutil.move(str(stage / metadata), site / metadata)


if __name__ == '__main__':
    install(*sys.argv[1:])
