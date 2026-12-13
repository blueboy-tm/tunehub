#!/usr/bin/env python3
"""Build-time only: prepare pinned official desktop binaries. No runtime fetch."""
import argparse
from contextlib import contextmanager
import errno
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import re
import tempfile
import urllib.request
import zipfile
import time

LOCK = Path(__file__).resolve().parents[1] / 'lib' / 'runtime.lock.json'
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


@contextmanager
def build_lock(path):
    # OS-owned locks are released even if a build process crashes.
    with path.open('a+b') as mutex:
        if os.name == 'nt':
            import msvcrt
            deadline = time.monotonic() + 600
            while True:
                mutex.seek(0)
                try:
                    msvcrt.locking(mutex.fileno(), msvcrt.LK_NBLCK, 1)
                    break
                except OSError as error:
                    if error.errno not in (errno.EACCES, errno.EAGAIN, errno.EDEADLK):
                        raise
                    if time.monotonic() >= deadline:
                        raise TimeoutError('runtime build lock timed out') from error
                    time.sleep(0.25)
            try:
                yield
            finally:
                mutex.seek(0)
                msvcrt.locking(mutex.fileno(), msvcrt.LK_UNLCK, 1)
        else:
            import fcntl
            fcntl.flock(mutex, fcntl.LOCK_EX)
            try:
                yield
            finally:
                fcntl.flock(mutex, fcntl.LOCK_UN)


def prepare(target, output, lock):
    if lock['schema'] != 1 or target not in lock['targets']:
        raise ValueError('unsupported runtime target')
    output = output.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    cache = output.parent / '_downloads'
    cache.mkdir(exist_ok=True)
    # Serialize builds sharing the same cache/output parent.
    with build_lock(output.parent / '.prepare.lock'):
        if target.startswith('macos-'):
            _prepare_macos(target, output, lock, cache)
        else:
            _prepare(target, output, lock, cache)


def safe_windows_parts(name):
    parts = name.split('/')
    for part in parts:
        if (not part or part in ('.', '..') or part.endswith((' ', '.'))
                or re.search(r'[<>:"\\|?*\x00-\x1f]', part)
                or part.split('.')[0].upper() in {
                    'CON', 'PRN', 'AUX', 'NUL', 'CONIN$', 'CONOUT$',
                    *(f'COM{i}' for i in '123456789¹²³'),
                    *(f'LPT{i}' for i in '123456789¹²³')}):
            raise ValueError('unsafe Windows archive path')
    return parts


def unpack_windows_yt(archive_path, stage, *, executable='yt-dlp.exe', posix=False,
                      alternate_executable=None):
    """Preserve the one-folder tree; normalize an explicitly allowed entry point."""
    seen = {}
    members = set()
    executables = []
    executable_names = {executable}
    if alternate_executable is not None:
        executable_names.add(alternate_executable)
    total = 0
    with zipfile.ZipFile(archive_path) as archive:
        if len(archive.infolist()) > 4096:
            raise ValueError('too many yt-dlp archive entries')
        for info in archive.infolist():
            # ZipInfo.filename is normalized (including backslashes on Windows
            # and NUL truncation). Validate the original archive member name.
            name = info.orig_filename
            if name != info.filename:
                raise ValueError('unsafe Windows archive path')
            if posix and not name.isascii():
                raise ValueError('non-ASCII macOS archive path')
            parts = safe_windows_parts(name[:-1] if info.is_dir() else name)
            mode = stat.S_IFMT(info.external_attr >> 16)
            if mode not in (0, stat.S_IFDIR if info.is_dir() else stat.S_IFREG):
                raise ValueError('unexpected yt-dlp archive file type')
            total += info.file_size
            if total > LIMIT:
                raise ValueError('yt-dlp archive too large')
            for i in range(1, len(parts) + 1):
                path = '/'.join(parts[:i])
                key = path.casefold()
                kind = 'dir' if i < len(parts) or info.is_dir() else 'file'
                if key in seen and seen[key] != (path, kind):
                    raise ValueError('colliding yt-dlp archive paths')
                seen[key] = (path, kind)
            if key in members:
                raise ValueError('duplicate yt-dlp archive member')
            members.add(key)
            dest = stage.joinpath('yt-dlp', *parts)
            if info.is_dir():
                dest.mkdir(parents=True, exist_ok=True)
                continue
            dest.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(info) as source, dest.open('xb') as out:
                shutil.copyfileobj(source, out)
            if posix:
                dest.chmod(0o755 if (info.external_attr >> 16) & 0o111 else 0o644)
            if parts[-1].lower() in executable_names:
                executables.append(dest.relative_to(stage).as_posix())
    if len(executables) != 1:
        raise ValueError(f'expected one {executable} in official archive')
    selected = stage / executables[0]
    if alternate_executable is not None and selected.name.lower() == alternate_executable:
        # Keep the existing app's manifest/loader contract, without modifying
        # the PE bytes or moving any of the one-folder dependencies.
        canonical = selected.with_name(executable)
        key = canonical.relative_to(stage / 'yt-dlp').as_posix().casefold()
        if key in seen:
            raise ValueError('colliding normalized yt-dlp executable path')
        selected.rename(canonical)
        selected = canonical
    return selected.relative_to(stage).as_posix()


def tree_files(root):
    files = {}
    for path in root.rglob('*'):
        if path.is_symlink() or getattr(path, 'is_junction', lambda: False)():
            raise ValueError('unexpected runtime link')
        if path.is_file():
            files[path.relative_to(root).as_posix()] = digest(path)
        elif not path.is_dir():
            raise ValueError('unexpected runtime file type')
    return files


def _prepare(target, output, lock, cache):
    spec = lock['targets'][target]
    windows = target.startswith('windows-')
    deno_name = 'deno.exe' if windows else 'deno'
    posix_permissions = os.name != 'nt' and not windows
    yt = spec['yt_dlp']
    deno = spec['deno']
    ytv, dv = lock['yt_dlp_version'], lock['deno_version']
    yfile = verified_asset(cache, f"https://github.com/yt-dlp/yt-dlp/releases/download/{ytv}/{yt['asset']}", yt['sha256'])
    dfile = verified_asset(cache, f"https://github.com/denoland/deno/releases/download/v{dv}/{deno['asset']}", deno['sha256'])
    with tempfile.TemporaryDirectory(dir=output.parent, prefix='.stage-') as temp:
        stage = Path(temp)
        if windows:
            yt_name = unpack_windows_yt(
                yfile, stage,
                alternate_executable='yt-dlp_arm64.exe' if target == 'windows-arm64' else None,
            )
        else:
            yt_name = 'yt-dlp'
            shutil.copyfile(yfile, stage / yt_name)
        # Deno is a single executable: extract only its exact expected member.
        with zipfile.ZipFile(dfile) as archive:
            entries = [info for info in archive.infolist() if info.filename == deno_name]
            if len(entries) != 1 or entries[0].file_size > LIMIT or entries[0].is_dir():
                raise ValueError('unexpected Deno archive')
            with archive.open(entries[0]) as source, (stage / deno_name).open('wb') as dest:
                shutil.copyfileobj(source, dest)
        files = tree_files(stage)
        manifest = {'schema': 2 if windows else 1, 'target': target,
                    'yt_dlp_version': ytv, 'deno_version': dv, 'files': files}
        if 'ejs_version' in lock:
            manifest['ejs_version'] = lock['ejs_version']
        if windows:
            manifest['yt_dlp_executable'] = yt_name
        # Cache is pinned by archive hashes, not by a possibly edited manifest.
        if output.is_dir():
            try:
                if (json.loads((output / 'manifest.json').read_text()) == manifest
                        and (not windows or tree_files(output) == {
                            **files, 'manifest.json': digest(output / 'manifest.json')})
                        and all((output / n).is_file() and not (output / n).is_symlink()
                                and digest(output / n) == h
                                and (not posix_permissions or os.access(output / n, os.X_OK))
                                for n, h in files.items())):
                    return manifest
            except (OSError, ValueError):
                pass
        if posix_permissions:
            for name in files:
                (stage / name).chmod(0o755)
        (stage / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
        output.mkdir(exist_ok=True)
        if windows:
            # Only replace the managed runtime. Refuse unrelated root entries.
            allowed = {'yt-dlp', 'yt-dlp.exe', 'deno.exe', 'manifest.json'}
            if any(p.name not in allowed for p in output.iterdir()):
                raise ValueError('unexpected files in managed runtime directory')
            (output / 'manifest.json').unlink(missing_ok=True)
            old = output / 'yt-dlp'
            if old.is_symlink() or getattr(old, 'is_junction', lambda: False)():
                raise ValueError('unexpected runtime link')
            if old.exists():
                shutil.rmtree(old)
            (output / 'yt-dlp.exe').unlink(missing_ok=True)
            os.replace(stage / 'yt-dlp', old)
            os.replace(stage / deno_name, output / deno_name)
            os.replace(stage / 'manifest.json', output / 'manifest.json')
        else:
            for name in (*files, 'manifest.json'):
                os.replace(stage / name, output / name)
        return manifest


def _prepare_macos(target, output, lock, cache):
    """Stage original signed bytes; never thin or re-sign the upstream binaries."""
    spec = lock['targets'][target]
    ytv, dv = lock['yt_dlp_version'], lock['deno_version']
    yt = spec['yt_dlp']
    yfile = verified_asset(cache, f"https://github.com/yt-dlp/yt-dlp/releases/download/{ytv}/{yt['asset']}", yt['sha256'])
    expected_denos = {'macos-arm64': {'deno-arm64'}, 'macos-x64': {'deno-x64'},
                      'macos-universal': {'deno-arm64', 'deno-x64'}}[target]
    if set(spec['denos']) != expected_denos:
        raise ValueError('incorrect macOS Deno architecture set')
    with tempfile.TemporaryDirectory(dir=output.parent, prefix='.stage-') as temp:
        stage = Path(temp)
        yt_name = unpack_windows_yt(yfile, stage, executable='yt-dlp_macos', posix=True)
        if yt_name != 'yt-dlp/yt-dlp_macos':
            raise ValueError('unexpected macOS yt-dlp layout')
        (stage / yt_name).chmod(0o755)
        for name, deno in spec['denos'].items():
            dfile = verified_asset(cache, f"https://github.com/denoland/deno/releases/download/v{dv}/{deno['asset']}", deno['sha256'])
            with zipfile.ZipFile(dfile) as archive:
                entries = [info for info in archive.infolist() if info.orig_filename == 'deno']
                if (len(entries) != 1 or entries[0].file_size > LIMIT or entries[0].is_dir()
                        or stat.S_IFMT(entries[0].external_attr >> 16) not in (0, stat.S_IFREG)):
                    raise ValueError('unexpected Deno archive')
                with archive.open(entries[0]) as source, (stage / name).open('xb') as dest:
                    shutil.copyfileobj(source, dest)
            (stage / name).chmod(0o755)
        files = tree_files(stage)
        manifest = {'schema': 2, 'target': target, 'yt_dlp_version': ytv,
                    'deno_version': dv, 'yt_dlp_executable': yt_name, 'files': files}
        if 'ejs_version' in lock:
            manifest['ejs_version'] = lock['ejs_version']
        # Preserve archive permissions as well as bytes; only executable members
        # need an executable mode. Rebuild if any staged mode was changed.
        if output.is_dir():
            try:
                if (json.loads((output / 'manifest.json').read_text()) == manifest
                        and tree_files(output) == {**files, 'manifest.json': digest(output / 'manifest.json')}
                        and (os.name == 'nt' or all(
                            stat.S_IMODE((output / n).stat().st_mode) == stat.S_IMODE((stage / n).stat().st_mode)
                            for n in files))):
                    return manifest
            except (OSError, ValueError):
                pass
        (stage / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
        output.mkdir(exist_ok=True)
        allowed = {'yt-dlp', 'deno-arm64', 'deno-x64', 'manifest.json'}
        if any(p.name not in allowed for p in output.iterdir()):
            raise ValueError('unexpected files in managed runtime directory')
        (output / 'manifest.json').unlink(missing_ok=True)
        for name in allowed - {'manifest.json'}:
            old = output / name
            if old.is_symlink() or getattr(old, 'is_junction', lambda: False)():
                raise ValueError('unexpected runtime link')
            if old.is_dir():
                shutil.rmtree(old)
            elif old.exists():
                old.unlink()
        for child in sorted(stage.iterdir(), key=lambda p: p.name == 'manifest.json'):
            os.replace(child, output / child.name)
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
