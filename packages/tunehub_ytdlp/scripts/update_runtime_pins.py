#!/usr/bin/env python3
"""Update bundled yt-dlp pins using upstream signed checksums (build host only)."""
import argparse
import copy
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
from urllib.error import URLError

from engine_release import LOCK, SHA, gh_api, upstream_checksums, version_tuple


def updated_lock(baseline, version, sums):
    if baseline['schema'] != 1:
        raise ValueError('unsupported runtime lock schema')
    if version_tuple(version) < version_tuple(baseline['yt_dlp_version']):
        raise ValueError('refusing to downgrade bundled yt-dlp')
    result = copy.deepcopy(baseline)
    assets = {'yt-dlp.tar.gz'}
    assets.update(spec['yt_dlp']['asset'] for spec in result['targets'].values())
    for asset in sorted(assets):
        if not isinstance(sums.get(asset), str) or not SHA.fullmatch(sums[asset]):
            raise ValueError(f'missing or invalid signed checksum: {asset}')
    result['yt_dlp_version'] = version
    result['mobile']['yt_dlp_source_sha256'] = sums['yt-dlp.tar.gz']
    for spec in result['targets'].values():
        spec['yt_dlp']['sha256'] = sums[spec['yt_dlp']['asset']]
    return result


def update(version, *, lock_path=LOCK, dry_run=False):
    version_tuple(version)
    if not shutil.which('gpg'):
        raise ValueError('GnuPG is required to verify upstream signatures')
    if lock_path.is_symlink() or not lock_path.is_file():
        raise ValueError('invalid runtime lock file')
    original = lock_path.read_bytes()
    baseline = json.loads(original)
    if version_tuple(version) < version_tuple(baseline['yt_dlp_version']):
        raise ValueError('refusing to downgrade bundled yt-dlp')
    release = gh_api(f'repos/yt-dlp/yt-dlp/releases/tags/{version}')
    if release.get('tag_name') != version or release.get('draft') is not False or release.get('prerelease') is not False:
        raise ValueError('requested version is not an official stable release')
    with tempfile.TemporaryDirectory(prefix='tunehub-pins-') as work:
        sums = upstream_checksums(version, Path(work))
    result = updated_lock(baseline, version, sums)
    # Preserve all unrelated pin and approval values; JSON formatting may change.
    if baseline == result:
        print(f'Bundled yt-dlp pins already match {version}')
        return False
    print(f"Bundled yt-dlp: {baseline['yt_dlp_version']} -> {version}")
    print('Signed source and all desktop checksums verified.')
    if dry_run:
        print('Dry run: runtime.lock.json unchanged.')
        return False
    # Atomic replacement, only after all checks pass. Do not overwrite a
    # lock edited while the network/signature checks were running.
    data = (json.dumps(result, indent=2, ensure_ascii=True) + '\n').encode()
    fd, name = tempfile.mkstemp(prefix='.runtime-lock-', dir=lock_path.parent)
    temp = Path(name)
    try:
        with os.fdopen(fd, 'wb') as output:
            output.write(data)
            output.flush()
            os.fsync(output.fileno())
        temp.chmod(stat.S_IMODE(lock_path.stat().st_mode))
        if lock_path.is_symlink() or lock_path.read_bytes() != original:
            raise ValueError('runtime lock changed during update; retry')
        os.replace(temp, lock_path)
    finally:
        temp.unlink(missing_ok=True)
    print('Updated runtime.lock.json. Review git diff and rebuild/test before release.')
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--yt-dlp', required=True, metavar='VERSION',
                        help='explicit official stable version, e.g. 2026.12.12')
    parser.add_argument('--dry-run', action='store_true',
                        help='verify signed metadata without modifying the lock')
    args = parser.parse_args()
    try:
        update(args.yt_dlp, dry_run=args.dry_run)
    except (ValueError, KeyError, TypeError, OSError, URLError, subprocess.SubprocessError) as error:
        print(f'Pin update failed: {error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
