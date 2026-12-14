"""Offline tests with inert synthetic source packages and ephemeral test keys."""

import copy
import hashlib
import io
from pathlib import Path
import stat
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import warnings
import zipfile

from modular_engine import (
    ARCHIVE, MANIFEST, _json_bytes, build, verify, verify_signature,
)
from modular_engine_archive import (
    EnginePackageError, FILE_MODE, MAX_MEMBER, EJS_PROVIDER, SOLVER, VENDOR_INFO,
    verify_archive,
)


YT = '2026.12.06'
EJS = '0.9.0'
DIST = f'yt_dlp_ejs-{EJS}.dist-info'
SCRIPT = b'// offline fixture\n'


def _digest(data):
    return hashlib.sha256(data).hexdigest()


def _files():
    script_hash = hashlib.sha3_512(SCRIPT).hexdigest()
    hashes = {f'yt.solver.{part}.min.js': script_hash for part in ('core', 'lib')}
    return {
        'yt_dlp/__init__.py': b'',
        'yt_dlp/globals.py': b'',
        'yt_dlp/utils/_jsruntime.py': b'',
        'yt_dlp/extractor/youtube/jsc/provider.py': b'',
        'yt_dlp/extractor/youtube/jsc/_registry.py': b'',
        'yt_dlp/extractor/youtube/pot/_provider.py': b'',
        'yt_dlp/version.py': f'__version__ = {YT!r}\n'.encode(),
        VENDOR_INFO: f'VERSION = {EJS!r}\nHASHES = {hashes!r}\n'.encode(),
        EJS_PROVIDER: b'class EJSBaseJCP:\n def _run_js_runtime(self, source): pass\n',
        'licenses/LICENSE': b'synthetic fixture',
        'yt_dlp_ejs/__init__.py': b'',
        'yt_dlp_ejs/_version.py': f'__version__ = version = {EJS!r}\n'.encode(),
        f'{DIST}/METADATA': f'Name: yt-dlp-ejs\nVersion: {EJS}\n'.encode(),
        f'{DIST}/licenses/LICENSE': b'synthetic fixture',
        f'{SOLVER}/core.min.js': SCRIPT,
        f'{SOLVER}/lib.min.js': SCRIPT,
    }


def _zip(files, extras=()):
    output = io.BytesIO()
    with zipfile.ZipFile(output, 'w', compression=zipfile.ZIP_DEFLATED) as zipped:
        for name, data, mode in [
            *((name, data, FILE_MODE) for name, data in files.items()),
            *extras,
        ]:
            entry = zipfile.ZipInfo(name)
            entry.create_system = 3
            entry.external_attr = mode << 16
            zipped.writestr(entry, data, compress_type=zipfile.ZIP_DEFLATED)
    return output.getvalue()


def _tar(files, extra=None):
    output = io.BytesIO()
    with tarfile.open(fileobj=output, mode='w:gz') as tar:
        for name, data in files.items():
            entry = tarfile.TarInfo('yt-dlp/' + name.removeprefix('licenses/'))
            entry.size = len(data)
            tar.addfile(entry, io.BytesIO(data))
        if extra is not None:
            tar.addfile(extra)
    return output.getvalue()


class ModularEngineTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.sources = self.root / 'sources'
        self.sources.mkdir()
        self.package = self.root / 'candidate'
        self.sig = self.root / 'approval.sig'
        self.lock = {
            'yt_dlp_version': YT,
            'ejs_version': EJS,
            'mobile': {
                'python_version': '3.14.10',
                'android_javet_version': '6.0.2',
                'android_bridge_protocol': 'embedded-v8-v1',
            },
        }
        self._write_sources()

    def _write_sources(self, extra_tar_entry=None):
        files = _files()
        tar = _tar({
            name: data for name, data in files.items()
            if name.startswith(('yt_dlp/', 'licenses/'))
        }, extra_tar_entry)
        wheel = _zip({
            name: data for name, data in files.items()
            if name.startswith(('yt_dlp_ejs/', f'{DIST}/'))
        })
        (self.sources / f'yt-dlp-{YT}.tar.gz').write_bytes(tar)
        (self.sources / f'yt_dlp_ejs-{EJS}-py3-none-any.whl').write_bytes(wheel)
        self.lock['mobile'].update({
            'yt_dlp_source_sha256': _digest(tar),
            'ejs_wheel_sha256': _digest(wheel),
        })

    def _keypair(self, name, algorithm='Ed25519'):
        private = self.root / f'{name}.private.pem'
        public = self.root / f'{name}.public.pem'
        subprocess.run(
            ['openssl', 'genpkey', '-algorithm', algorithm, '-out', str(private)],
            check=True, capture_output=True,
        )
        subprocess.run(
            ['openssl', 'pkey', '-in', str(private), '-pubout', '-out', str(public)],
            check=True, capture_output=True,
        )
        return private, public

    def _sign(self, manifest_path, private):
        subprocess.run(
            ['openssl', 'pkeyutl', '-sign', '-rawin', '-inkey', str(private),
             '-in', str(manifest_path), '-out', str(self.sig)],
            check=True, capture_output=True,
        )

    def _approve(self, edit=None):
        data = build(self.sources, self.package, self.lock, 1)
        if edit is not None:
            edit(data)
        path = self.package / MANIFEST
        path.write_bytes(_json_bytes(data))
        private, public = self._keypair('approval')
        self._sign(path, private)
        return data, public

    def test_deterministic_package_and_manifest(self):
        first = build(self.sources, self.package, self.lock, 1)
        second = self.root / 'second'
        build(self.sources, second, self.lock, 1)
        for name in (ARCHIVE, MANIFEST):
            self.assertEqual((self.package / name).read_bytes(), (second / name).read_bytes())
        archive = (self.package / ARCHIVE).read_bytes()
        self.assertEqual(first['payload']['bytes'], len(archive))
        self.assertEqual(verify_archive(archive, YT, EJS), _files())

    def test_reviewed_upstream_digest_is_required(self):
        path = self.sources / f'yt-dlp-{YT}.tar.gz'
        path.write_bytes(b'different archive')
        with self.assertRaisesRegex(EnginePackageError, 'reviewed runtime lock'):
            build(self.sources, self.package, self.lock, 1)
        self.assertFalse(self.package.exists())

    def test_missing_input_leaves_no_candidate_and_never_fetches(self):
        (self.sources / f'yt-dlp-{YT}.tar.gz').unlink()
        with patch('urllib.request.urlopen') as request:
            with self.assertRaises(FileNotFoundError):
                build(self.sources, self.package, self.lock, 1)
            request.assert_not_called()
        self.assertFalse(self.package.exists())

    def test_upstream_tar_member_types_are_checked(self):
        member = tarfile.TarInfo('yt-dlp/yt_dlp/symlink.py')
        member.type = tarfile.SYMTYPE
        member.linkname = '../../outside'
        self._write_sources(member)
        with self.assertRaisesRegex(EnginePackageError, 'upstream source archive'):
            build(self.sources, self.package, self.lock, 1)

    def test_verified_signature_and_payload(self):
        approved, key = self._approve()
        self.assertEqual(verify(self.package, self.sig, key, self.lock), approved)

    def test_wrong_key_modified_manifest_and_truncated_signature(self):
        _, key = self._approve()
        _, other = self._keypair('untrusted')
        with self.assertRaisesRegex(EnginePackageError, 'signature verification failed'):
            verify(self.package, self.sig, other, self.lock)
        path = self.package / MANIFEST
        path.write_bytes(path.read_bytes().replace(b'"sequence":1', b'"sequence":2'))
        with self.assertRaisesRegex(EnginePackageError, 'signature verification failed'):
            verify(self.package, self.sig, key, self.lock)
        self.sig.write_bytes(self.sig.read_bytes()[:-1])
        with self.assertRaisesRegex(EnginePackageError, 'signature length'):
            verify(self.package, self.sig, key, self.lock)

    def test_even_valid_sized_signatures_require_ed25519_keys(self):
        _, public = self._keypair('wrong-algorithm', 'X25519')
        with self.assertRaisesRegex(EnginePackageError, 'not an Ed25519'):
            verify_signature(b'{}', bytes(64), public.read_bytes())

    def test_payload_tampering_and_interrupted_download_are_rejected(self):
        _, key = self._approve()
        path = self.package / ARCHIVE
        data = path.read_bytes()
        path.write_bytes(data[:-1] + bytes([data[-1] ^ 1]))
        with self.assertRaisesRegex(EnginePackageError, 'checksum mismatch'):
            verify(self.package, self.sig, key, self.lock)
        path.write_bytes(data[:100])
        with self.assertRaisesRegex(EnginePackageError, 'checksum mismatch'):
            verify(self.package, self.sig, key, self.lock)

    def test_signed_package_still_rejects_unsupported_runtime_versions(self):
        _, key = self._approve()
        for field, value in [
            ('python_version', '3.15.0'),
            ('android_javet_version', '6.0.3'),
            ('android_bridge_protocol', 'embedded-v8-v2'),
        ]:
            with self.subTest(field=field):
                runtime = copy.deepcopy(self.lock)
                runtime['mobile'][field] = value
                with self.assertRaisesRegex(EnginePackageError, 'incompatible fixed runtime or bridge'):
                    verify(self.package, self.sig, key, runtime)

    def test_signed_package_for_another_channel_is_rejected(self):
        _, key = self._approve(lambda manifest: manifest.update(channel='android-google-play'))
        with self.assertRaisesRegex(EnginePackageError, 'distribution channel'):
            verify(self.package, self.sig, key, self.lock)

    def test_legacy_android_contract_is_rejected_even_when_signed(self):
        _, key = self._approve(lambda manifest: manifest.update(
            runtime={'python': '3.14.10', 'quickjs_ng': '0.18.0',
                     'bridge_protocol': 'embedded-js-v1'}))
        with self.assertRaisesRegex(EnginePackageError, 'incompatible fixed runtime or bridge'):
            verify(self.package, self.sig, key, self.lock)

    def test_signed_archive_entries_are_validated_after_checksum(self):
        def replace_payload(manifest):
            archive = _zip(_files(), [('yt_dlp/extra.so', b'fixture', FILE_MODE)])
            (self.package / ARCHIVE).write_bytes(archive)
            manifest['payload'].update(bytes=len(archive), sha256=_digest(archive))

        _, key = self._approve(replace_payload)
        with self.assertRaisesRegex(EnginePackageError, 'unsupported engine file'):
            verify(self.package, self.sig, key, self.lock)

    def test_ambiguous_signed_manifest_is_rejected(self):
        build(self.sources, self.package, self.lock, 1)
        path = self.package / MANIFEST
        path.write_bytes(path.read_bytes().replace(b'"sequence":1', b'"sequence":2,"sequence":1'))
        private, public = self._keypair('approval')
        self._sign(path, private)
        with self.assertRaisesRegex(EnginePackageError, 'not canonical JSON'):
            verify(self.package, self.sig, public, self.lock)

    def test_component_versions_must_match_the_source_files(self):
        for path, content in [
            ('yt_dlp/version.py', b'__version__ = "2027.01.01"'),
            (f'{DIST}/METADATA', b'Name: yt-dlp-ejs\nVersion: 1.0.0'),
            ('yt_dlp_ejs/_version.py', b'version = "1.0.0"'),
        ]:
            with self.subTest(path=path):
                with self.assertRaisesRegex(EnginePackageError, 'engine version mismatch'):
                    verify_archive(_zip({**_files(), path: content}), YT, EJS)

    def test_ejs_pair_must_match_yt_dlp_version_and_script_hashes(self):
        for path, content, error in [
            (VENDOR_INFO, _files()[VENDOR_INFO].replace(b'0.9.0', b'1.0.0'), 'vendor series'),
            (f'{SOLVER}/lib.min.js', b'// different', 'vendor hash'),
            (EJS_PROVIDER, b'class EJSBaseJCP: pass', 'provider hook'),
        ]:
            with self.subTest(path=path):
                with self.assertRaisesRegex(EnginePackageError, error):
                    verify_archive(_zip({**_files(), path: content}), YT, EJS)

    def test_ejs_patch_in_the_same_series_still_requires_exact_script_hashes(self):
        newer = '0.9.1'
        payload = {}
        for path, content in _files().items():
            if path in {'yt_dlp_ejs/_version.py', f'{DIST}/METADATA'}:
                content = content.replace(EJS.encode(), newer.encode())
            payload[path.replace(DIST, f'yt_dlp_ejs-{newer}.dist-info')] = content
        self.assertEqual(verify_archive(_zip(payload), YT, newer), payload)
        payload[f'{SOLVER}/core.min.js'] = b'// different patch'
        with self.assertRaisesRegex(EnginePackageError, 'vendor hash'):
            verify_archive(_zip(payload), YT, newer)

    def test_zip_rejects_malicious_layout_and_entry_types(self):
        entries = [
            ('../outside.py', b'', FILE_MODE),
            ('yt_dlp/../../outside.py', b'', FILE_MODE),
            ('/yt_dlp/private.py', b'', FILE_MODE),
            ('yt_dlp\\private.py', b'', FILE_MODE),
            ('yt_dlp/ALIAS.py', b'/outside', stat.S_IFLNK | 0o777),
            ('yt_dlp/private.py', b'', FILE_MODE | 0o111),
            ('yt_dlp/native.so', b'', FILE_MODE),
            ('fixed/sitecustomize.py', b'', FILE_MODE),
            ('yt_dlp/VERSION.py', b'', FILE_MODE),
            ('yt_dlp/version.py/inner.py', b'', FILE_MODE),
            ('yt_dlp/version.py', b'', FILE_MODE),
            ('yt_dlp/oversize.py', bytes(MAX_MEMBER + 1), FILE_MODE),
        ]
        for entry in entries:
            with self.subTest(name=entry[0]), warnings.catch_warnings():
                warnings.filterwarnings('ignore', 'Duplicate name:', UserWarning)
                archive = _zip(_files(), [entry])
                with self.assertRaises(EnginePackageError):
                    verify_archive(archive, YT, EJS)

    def test_staging_failure_leaves_no_candidate_or_temporary_files(self):
        write = Path.write_bytes

        def interrupted(path, data):
            if path.name == MANIFEST:
                raise OSError('simulated interruption')
            return write(path, data)

        with patch.object(Path, 'write_bytes', interrupted):
            with self.assertRaises(OSError):
                build(self.sources, self.package, self.lock, 1)
        self.assertFalse(self.package.exists())
        self.assertEqual(list(self.root.glob('.engine-candidate-*')), [])


if __name__ == '__main__':
    unittest.main()
