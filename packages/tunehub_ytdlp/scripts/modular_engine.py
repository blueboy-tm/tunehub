"""Build and verify a candidate mobile engine package without importing its code."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile

from modular_engine_archive import (
    EnginePackageError, MAX_ARCHIVE, build_archive, is_engine_version, verify_archive,
)
from prepare_runtime import LOCK


CHANNEL = 'android-v8-standalone'
KIND = 'tunehub.modular-engine'
ARCHIVE = 'engine.zip'
MANIFEST = 'engine-manifest.json'
MAX_MANIFEST = 16 * 1024
ED25519_SPKI = bytes.fromhex('302a300506032b6570032100')
SHA256 = re.compile(r'[a-f0-9]{64}')


def _bounded_read(path, limit):
    with path.open('rb') as source:
        data = source.read(limit + 1)
    if len(data) > limit:
        raise EnginePackageError('input exceeds size limit')
    return data


def _sha256(data):
    return hashlib.sha256(data).hexdigest()


def _json_bytes(value):
    return (json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=True) + '\n').encode()


def _installed_runtime(lock):
    mobile = lock['mobile']
    return {
        'python': mobile['python_version'],
        'javet': mobile['android_javet_version'],
        'bridge_protocol': mobile['android_bridge_protocol'],
    }


def _sources(versions, hashes):
    yt_dlp, ejs = versions['yt_dlp'], versions['ejs']
    return {
        'yt_dlp': {
            'url': f'https://github.com/yt-dlp/yt-dlp/releases/download/{yt_dlp}/yt-dlp.tar.gz',
            'sha256': hashes['yt_dlp'],
        },
        'ejs': {
            'url': f'https://github.com/yt-dlp/ejs/releases/download/{ejs}/yt_dlp_ejs-{ejs}-py3-none-any.whl',
            'sha256': hashes['ejs'],
        },
    }


def _digest(value):
    return isinstance(value, str) and SHA256.fullmatch(value) is not None


def _manifest(raw, expected_runtime):
    try:
        data = json.loads(raw)
        if _json_bytes(data) != raw or not isinstance(data, dict):
            raise EnginePackageError('manifest is not canonical JSON')
        if set(data) != {'kind', 'schema', 'channel', 'sequence', 'components',
                         'runtime', 'payload', 'upstream'}:
            raise EnginePackageError('unsupported manifest fields')
        if data['kind'] != KIND or type(data['schema']) is not int or data['schema'] != 1:
            raise EnginePackageError('unsupported engine manifest')
        if data['channel'] != CHANNEL:
            raise EnginePackageError('unsupported engine distribution channel')
        if type(data['sequence']) is not int or not 0 < data['sequence'] < 2**53:
            raise EnginePackageError('invalid release sequence')
        if data['runtime'] != expected_runtime:
            raise EnginePackageError('incompatible fixed runtime or bridge')
        versions = data['components']
        if set(versions) != {'yt_dlp', 'ejs'} or not all(map(is_engine_version, versions.values())):
            raise EnginePackageError('invalid engine versions')
        payload = data['payload']
        if (set(payload) != {'file', 'bytes', 'sha256'} or payload['file'] != ARCHIVE
                or type(payload['bytes']) is not int or not 0 < payload['bytes'] <= MAX_ARCHIVE
                or not _digest(payload['sha256'])):
            raise EnginePackageError('invalid engine payload metadata')
        upstream = data['upstream']
        hashes = {name: upstream[name]['sha256'] for name in ('yt_dlp', 'ejs')}
        if not all(map(_digest, hashes.values())) or upstream != _sources(versions, hashes):
            raise EnginePackageError('unexpected upstream release sources')
        return data
    except EnginePackageError:
        raise
    except (KeyError, ValueError, TypeError, AttributeError, RecursionError) as exc:
        raise EnginePackageError('invalid engine manifest') from exc


def verify_signature(manifest, signature, public_key):
    if len(signature) != 64:
        raise EnginePackageError('invalid Ed25519 signature length')
    try:
        public_der = subprocess.run(
            ['openssl', 'pkey', '-pubin', '-outform', 'DER'],
            input=public_key, capture_output=True, check=True, timeout=10,
        ).stdout
        if len(public_der) != len(ED25519_SPKI) + 32 or not public_der.startswith(ED25519_SPKI):
            raise EnginePackageError('trusted key is not an Ed25519 public key')
        # pkeyutl requires seekable input for one-shot Ed25519 operations.
        with tempfile.TemporaryDirectory(prefix='tunehub-engine-verify-') as temp:
            root = Path(temp)
            (root / 'key.der').write_bytes(public_der)
            (root / 'manifest').write_bytes(manifest)
            (root / 'signature').write_bytes(signature)
            subprocess.run(
                ['openssl', 'pkeyutl', '-verify', '-rawin', '-pubin', '-keyform', 'DER',
                 '-inkey', str(root / 'key.der'), '-in', str(root / 'manifest'),
                 '-sigfile', str(root / 'signature')],
                capture_output=True, check=True, timeout=10,
            )
    except (OSError, subprocess.SubprocessError) as exc:
        raise EnginePackageError('engine manifest signature verification failed') from exc


def build(source_cache, output, lock, sequence):
    mobile = lock['mobile']
    versions = {'yt_dlp': lock['yt_dlp_version'], 'ejs': lock['ejs_version']}
    if not all(map(is_engine_version, versions.values())):
        raise EnginePackageError('invalid pinned engine versions')
    hashes = {'yt_dlp': mobile['yt_dlp_source_sha256'], 'ejs': mobile['ejs_wheel_sha256']}
    source = _bounded_read(source_cache / f"yt-dlp-{versions['yt_dlp']}.tar.gz", MAX_ARCHIVE)
    wheel = _bounded_read(source_cache / f"yt_dlp_ejs-{versions['ejs']}-py3-none-any.whl", MAX_ARCHIVE)
    if _sha256(source) != hashes['yt_dlp'] or _sha256(wheel) != hashes['ejs']:
        raise EnginePackageError('upstream archive differs from reviewed runtime lock')
    archive = build_archive(source, wheel, versions['yt_dlp'], versions['ejs'])
    runtime = _installed_runtime(lock)
    data = {
        'kind': KIND, 'schema': 1, 'channel': CHANNEL, 'sequence': sequence,
        'components': versions, 'runtime': runtime, 'upstream': _sources(versions, hashes),
        'payload': {'file': ARCHIVE, 'bytes': len(archive), 'sha256': _sha256(archive)},
    }
    raw = _json_bytes(data)
    _manifest(raw, runtime)
    if output.exists() or output.is_symlink():
        raise EnginePackageError('candidate output already exists')
    with tempfile.TemporaryDirectory(prefix='.engine-candidate-', dir=output.parent) as temp:
        stage = Path(temp) / 'candidate'
        stage.mkdir(mode=0o700)
        (stage / ARCHIVE).write_bytes(archive)
        (stage / MANIFEST).write_bytes(raw)
        stage.rename(output)
    return data


def verify(package, signature, key, lock):
    raw = _bounded_read(package / MANIFEST, MAX_MANIFEST)
    verify_signature(raw, _bounded_read(signature, 64), _bounded_read(key, 4096))
    data = _manifest(raw, _installed_runtime(lock))
    payload = data['payload']
    archive = _bounded_read(package / ARCHIVE, payload['bytes'])
    if len(archive) != payload['bytes'] or _sha256(archive) != payload['sha256']:
        raise EnginePackageError('engine payload checksum mismatch')
    versions = data['components']
    verify_archive(archive, versions['yt_dlp'], versions['ejs'])
    return data


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime-lock', type=Path, default=LOCK, help='reviewed build-host lock')
    command = parser.add_subparsers(dest='command', required=True)
    candidate = command.add_parser('build', help='create an unsigned candidate from locally cached pins')
    candidate.add_argument('--source-cache', required=True, type=Path)
    candidate.add_argument('--output', required=True, type=Path, help='new directory under build output')
    candidate.add_argument('--sequence', required=True, type=int)
    verification = command.add_parser('verify', help='verify an approved package with an out-of-band key')
    verification.add_argument('--package', required=True, type=Path)
    verification.add_argument('--signature', required=True, type=Path)
    verification.add_argument('--public-key', required=True, type=Path)
    args = parser.parse_args()
    try:
        lock = json.loads(_bounded_read(args.runtime_lock, 128 * 1024))
        if args.command == 'build':
            result = build(args.source_cache, args.output, lock, args.sequence)
            print(f"Unsigned candidate: {result['payload']['bytes']:,} bytes")
        else:
            result = verify(args.package, args.signature, args.public_key, lock)
            print(f"Verified signed package: {result['payload']['bytes']:,} bytes")
        print(f"Engine SHA-256: {result['payload']['sha256']}")
    except (OSError, ValueError, KeyError, TypeError) as exc:
        parser.exit(1, f'{exc}\n')


if __name__ == '__main__':
    main()
