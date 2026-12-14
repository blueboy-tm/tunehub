#!/usr/bin/env python3
"""Apply only the reviewed yt-dlp pins from the signed publication artifact."""
import argparse
import json
import os
from pathlib import Path
import stat
import tempfile

from engine_release import LOCK, read_json, require, upstream_checksums, verify_index
from update_runtime_pins import updated_lock


def apply(root, digest, lock_path=LOCK, *, check_only=False):
    require(lock_path.is_file() and not lock_path.is_symlink(), 'invalid runtime lock')
    original = lock_path.read_bytes()
    baseline = json.loads(original)
    index = verify_index(root, digest, signed=True)
    reviewed = read_json(root / 'reviewed-lock.json')
    with tempfile.TemporaryDirectory(prefix='reviewed-pins-') as work:
        sums = upstream_checksums(index['version'], Path(work))
    expected = updated_lock(baseline, index['version'], sums)
    require(reviewed == expected, 'reviewed lock changes unrelated pins or differs from signed upstream checksums')
    if check_only or baseline == expected:
        return False
    fd, name = tempfile.mkstemp(prefix='.runtime-lock-', dir=lock_path.parent)
    temp = Path(name)
    try:
        with os.fdopen(fd, 'wb') as output:
            output.write((json.dumps(expected, indent=2) + '\n').encode())
            output.flush()
            os.fsync(output.fileno())
        temp.chmod(stat.S_IMODE(lock_path.stat().st_mode))
        require(not lock_path.is_symlink() and lock_path.read_bytes() == original,
                'runtime lock changed during validation')
        os.replace(temp, lock_path)
    finally:
        temp.unlink(missing_ok=True)
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--signed', type=Path, required=True)
    parser.add_argument('--digest', required=True)
    parser.add_argument('--check-only', action='store_true')
    args = parser.parse_args()
    apply(args.signed, args.digest, check_only=args.check_only)


if __name__ == '__main__':
    main()
