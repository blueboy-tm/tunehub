#!/usr/bin/env python3
"""Build-time only: prepare pinned official Linux binaries. No runtime fetch."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import tempfile
import urllib.request
import zipfile
import fcntl

LOCK = Path(__file__).resolve().parents[1] / 'runtime.lock.json'
LIMIT = 256 * 1024 * 1024


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as source:
        for block in iter(lambda: source.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()


def download(url, path):
    request = urllib.request.Request(url, headers={'User-Agent': 'TuneHub-build/1'})
    with urllib.request.urlopen(request, timeout=60) as response, path.open('wb') as out:
        if not response.geturl().startswith('https://'):
            raise ValueError('non-HTTPS download')
        total = 0
        while block := response.read(1024 * 1024):
            total += len(block)
            if total > LIMIT:
                raise ValueError('release asset too large')
            out.write(block)


def verified_asset(cache, url, expected):
    if len(expected) != 64 or any(c not in '0123456789abcdef' for c in expected):
        raise ValueError('invalid lock digest')
    path = cache / expected
    if path.is_file() and digest(path) == expected:
        return path
    fd, tmp = tempfile.mkstemp(dir=cache)
    os.close(fd)
    tmp = Path(tmp)
    try:
        download(url, tmp)
        if digest(tmp) != expected:
            raise ValueError('upstream SHA-256 mismatch')
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)
    return path


def prepare(target, output, lock):
    if lock['schema'] != 1 or target not in lock['targets']:
        raise ValueError('unsupported runtime target')
    output = output.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    cache = output.parent / '_downloads'
    cache.mkdir(exist_ok=True)
    # Serialize builds sharing the same cache/output parent.
    with (output.parent / '.prepare.lock').open('a') as mutex:
        fcntl.flock(mutex, fcntl.LOCK_EX)
        _prepare(target, output, lock, cache)


def _prepare(target, output, lock, cache):
    spec = lock['targets'][target]
    yt = spec['yt_dlp']
    deno = spec['deno']
    ytv, dv = lock['yt_dlp_version'], lock['deno_version']
    yfile = verified_asset(cache, f"https://github.com/yt-dlp/yt-dlp/releases/download/{ytv}/{yt['asset']}", yt['sha256'])
    dfile = verified_asset(cache, f"https://github.com/denoland/deno/releases/download/v{dv}/{deno['asset']}", deno['sha256'])
    # Extract only the exact expected member; never unpack arbitrary paths.
    with tempfile.TemporaryDirectory(dir=output.parent, prefix='.stage-') as temp:
        stage = Path(temp)
        shutil.copyfile(yfile, stage / 'yt-dlp')
        with zipfile.ZipFile(dfile) as archive:
            entries = [info for info in archive.infolist() if info.filename == 'deno']
            if len(entries) != 1 or entries[0].file_size > LIMIT or entries[0].is_dir():
                raise ValueError('unexpected Deno archive')
            with archive.open(entries[0]) as source, (stage / 'deno').open('wb') as dest:
                shutil.copyfileobj(source, dest)
        files = {name: digest(stage / name) for name in ('yt-dlp', 'deno')}
        manifest = {'schema': 1, 'target': target, 'yt_dlp_version': ytv,
                    'deno_version': dv, 'files': files}
        # Cache is pinned by archive hashes, not by a possibly edited manifest.
        if output.is_dir():
            try:
                if (json.loads((output / 'manifest.json').read_text()) == manifest
                        and all((output / n).is_file() and not (output / n).is_symlink()
                                and digest(output / n) == h and os.access(output / n, os.X_OK)
                                for n, h in files.items())):
                    return manifest
            except (OSError, ValueError):
                pass
        for name in files:
            (stage / name).chmod(0o755)
        (stage / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
        output.mkdir(exist_ok=True)
        # Install verified files first, manifest last. A partial write fails
        # validation; build staging is not a hot-update mechanism.
        for name in (*files, 'manifest.json'):
            os.replace(stage / name, output / name)
        return manifest


def main():
    lock = json.loads(LOCK.read_text())
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--target', required=True, choices=lock['targets'])
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args()
    prepare(args.target, args.output, lock)
    print(f'Prepared verified TuneHub runtime: {args.target}')


if __name__ == '__main__':
    main()
