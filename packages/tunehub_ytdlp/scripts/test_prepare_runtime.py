"""Offline fixture tests; no real binaries or network requests."""
import json
import os
from pathlib import Path
import shutil
import stat
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import prepare_runtime as runtime


class RuntimeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.yt = self.root / 'yt-fixture'
        self.yt.write_bytes(b'fake yt-dlp')
        self.deno = self.root / 'deno.zip'
        with zipfile.ZipFile(self.deno, 'w') as z:
            z.writestr('deno', b'fake deno')
            z.writestr('../not-extracted', b'bad')
        self.lock = {'schema': 1, 'yt_dlp_version': 'test', 'deno_version': 'test',
                     'targets': {'linux-x64': {
                         'yt_dlp': {'asset': 'yt-fixture', 'sha256': runtime.digest(self.yt)},
                         'deno': {'asset': 'deno.zip', 'sha256': runtime.digest(self.deno)}}}}
        self.output = self.root / 'build' / 'linux-x64'

    def download(self, url, destination):
        shutil.copyfile(self.deno if url.endswith('deno.zip') else self.yt, destination)

    def prepare(self):
        return runtime.prepare('linux-x64', self.output, self.lock)

    def test_prepare_and_cache_reuse(self):
        with patch.object(runtime, 'download', side_effect=self.download) as download:
            self.prepare()
            self.prepare()
            self.assertEqual(download.call_count, 2)
        self.assertEqual((self.output / 'deno').read_bytes(), b'fake deno')
        self.assertEqual((self.output / 'yt-dlp').read_bytes(), b'fake yt-dlp')
        self.assertFalse((self.output.parent / 'not-extracted').exists())
        if os.name != 'nt':
            self.assertEqual((self.output / 'yt-dlp').stat().st_mode & 0o777, 0o755)
        manifest = json.loads((self.output / 'manifest.json').read_text())
        self.assertEqual(manifest['files']['deno'], runtime.digest(self.output / 'deno'))

    def test_tampered_asset_rejected_before_install(self):
        self.yt.write_bytes(b'changed')
        with patch.object(runtime, 'download', side_effect=self.download):
            with self.assertRaisesRegex(ValueError, 'SHA-256'):
                self.prepare()
        self.assertFalse((self.output / 'manifest.json').exists())

    def test_corrupt_bundle_repaired_from_pinned_cache(self):
        with patch.object(runtime, 'download', side_effect=self.download) as download:
            self.prepare()
            (self.output / 'deno').write_bytes(b'tampered')
            self.prepare()
            self.assertEqual(download.call_count, 2)
        self.assertEqual((self.output / 'deno').read_bytes(), b'fake deno')

    def test_archive_without_expected_member_fails(self):
        with zipfile.ZipFile(self.deno, 'w') as z:
            z.writestr('../deno', b'bad')
        self.lock['targets']['linux-x64']['deno']['sha256'] = runtime.digest(self.deno)
        with patch.object(runtime, 'download', side_effect=self.download):
            with self.assertRaisesRegex(ValueError, 'Deno archive'):
                self.prepare()
        self.assertFalse((self.output / 'manifest.json').exists())

    def windows_fixture(self, target):
        with zipfile.ZipFile(self.yt, 'w') as z:
            exe = 'yt-dlp_arm64.exe' if target == 'windows-arm64' else 'yt-dlp.exe'
            z.writestr(f'official/{exe}', b'fake yt-dlp')
            z.writestr('official/_internal/python.dll', b'fake python')
        with zipfile.ZipFile(self.deno, 'w') as z:
            z.writestr('deno.exe', b'fake windows deno')
            z.writestr('../not-extracted.exe', b'bad')
        self.lock['targets'][target] = {
            'yt_dlp': {'asset': 'yt-fixture', 'sha256': runtime.digest(self.yt)},
            'deno': {'asset': 'deno.zip', 'sha256': runtime.digest(self.deno)},
        }
        return self.root / 'build' / 'folder with spaces' / target

    def test_windows_exe_names_manifest_and_cache(self):
        for target in ('windows-x64', 'windows-arm64'):
            with self.subTest(target=target):
                output = self.windows_fixture(target)
                with patch.object(runtime, 'download', side_effect=self.download) as download:
                    runtime.prepare(target, output, self.lock)
                    runtime.prepare(target, output, self.lock)
                    self.assertLessEqual(download.call_count, 2)
                    (output / 'deno.exe').write_bytes(b'corrupt')
                    (output / 'yt-dlp/official/_internal/python.dll').write_bytes(b'corrupt')
                    (output / 'yt-dlp/official/_internal/stale.dll').write_bytes(b'old')
                    (output / 'yt-dlp.exe').write_bytes(b'old onefile')
                    runtime.prepare(target, output, self.lock)
                self.assertEqual((output / 'deno.exe').read_bytes(), b'fake windows deno')
                self.assertEqual((output / 'yt-dlp/official/yt-dlp.exe').read_bytes(), b'fake yt-dlp')
                self.assertFalse((output / 'yt-dlp/official/yt-dlp_arm64.exe').exists())
                self.assertFalse((output / 'deno').exists())
                self.assertFalse((output.parent / 'not-extracted.exe').exists())
                manifest = json.loads((output / 'manifest.json').read_text())
                self.assertEqual(manifest['target'], target)
                self.assertEqual(manifest['schema'], 2)
                self.assertEqual(manifest['yt_dlp_executable'], 'yt-dlp/official/yt-dlp.exe')
                self.assertEqual(set(manifest['files']), {'yt-dlp/official/yt-dlp.exe',
                    'yt-dlp/official/_internal/python.dll', 'deno.exe'})
                self.assertEqual((output / 'yt-dlp/official/_internal/python.dll').read_bytes(), b'fake python')
                self.assertFalse((output / 'yt-dlp/official/_internal/stale.dll').exists())
                self.assertFalse((output / 'yt-dlp.exe').exists())
                self.assertEqual(manifest['files']['deno.exe'], runtime.digest(output / 'deno.exe'))

    def test_windows_arm64_rejects_ambiguous_or_colliding_entry_point(self):
        for other, error in (
            ('yt-dlp.exe', 'expected one'),
            ('YT-DLP.EXE/dependency.dll', 'colliding normalized'),
        ):
            with self.subTest(other=other):
                with zipfile.ZipFile(self.yt, 'w') as z:
                    z.writestr('yt-dlp_arm64.exe', b'arm64')
                    z.writestr(other, b'fixture')
                with tempfile.TemporaryDirectory(dir=self.root) as stage:
                    with self.assertRaisesRegex(ValueError, error):
                        runtime.unpack_windows_yt(
                            self.yt, Path(stage), alternate_executable='yt-dlp_arm64.exe',
                        )

    def test_windows_x64_rejects_arm64_only_entry_point(self):
        with zipfile.ZipFile(self.yt, 'w') as z:
            z.writestr('yt-dlp_arm64.exe', b'arm64')
        with tempfile.TemporaryDirectory(dir=self.root) as stage:
            with self.assertRaisesRegex(ValueError, 'expected one'):
                runtime.unpack_windows_yt(self.yt, Path(stage))

    def test_windows_rejects_wrong_zip_member(self):
        target = 'windows-x64'
        output = self.windows_fixture(target)
        with zipfile.ZipFile(self.deno, 'w') as z:
            z.writestr('deno', b'wrong name')
        self.lock['targets'][target]['deno']['sha256'] = runtime.digest(self.deno)
        with patch.object(runtime, 'download', side_effect=self.download):
            with self.assertRaisesRegex(ValueError, 'Deno archive'):
                runtime.prepare(target, output, self.lock)
        self.assertFalse((output / 'manifest.json').exists())

    def test_windows_archive_root_executable(self):
        target = 'windows-x64'
        output = self.windows_fixture(target)
        with zipfile.ZipFile(self.yt, 'w') as z:
            z.writestr('yt-dlp.exe', b'exe')
            z.writestr('_internal/python.dll', b'dll')
        self.lock['targets'][target]['yt_dlp']['sha256'] = runtime.digest(self.yt)
        with patch.object(runtime, 'download', side_effect=self.download):
            runtime.prepare(target, output, self.lock)
        manifest = json.loads((output / 'manifest.json').read_text())
        self.assertEqual(manifest['yt_dlp_executable'], 'yt-dlp/yt-dlp.exe')

    def test_windows_rejects_unsafe_archive_members(self):
        for name in ('../evil.dll', '/evil.dll', 'C:/evil.dll', 'a\\evil.dll',
                     'NUL.txt', 'a/COM1.dll', 'a/foo.dll:stream', 'a/../evil.dll',
                     'a./evil.dll', 'A/DLL.dll', 'a/child.dll',
                     'nul\x00suffix.dll', 'a//'):
            with self.subTest(name=name):
                with zipfile.ZipFile(self.yt, 'w') as z:
                    z.writestr('yt-dlp.exe', b'exe')
                    z.writestr('a/dll.dll', b'dll')
                    if name == 'a/child.dll':
                        info = zipfile.ZipInfo(name)
                        info.create_system = 3
                        info.external_attr = (stat.S_IFLNK | 0o777) << 16
                        z.writestr(info, b'outside')
                    else:
                        # ZipInfo normalizes backslashes on Windows and truncates
                        # NULs everywhere. Preserve the deliberately invalid name
                        # in the actual ZIP headers, not just the test variable.
                        info = zipfile.ZipInfo(name)
                        info.filename = name
                        z.writestr(info, b'bad')
                with zipfile.ZipFile(self.yt) as z:
                    self.assertIn(name, [i.orig_filename for i in z.infolist()])
                with tempfile.TemporaryDirectory(dir=self.root) as stage:
                    with self.assertRaises(ValueError):
                        runtime.unpack_windows_yt(self.yt, Path(stage))

    def test_windows_zip_normalization_cannot_hide_backslash(self):
        name = 'a\\evil.dll'
        with zipfile.ZipFile(self.yt, 'w') as z:
            z.writestr('yt-dlp.exe', b'exe')
            info = zipfile.ZipInfo(name)
            info.filename = name
            z.writestr(info, b'bad')
        # Exercise the Windows zipfile separator behavior even on Linux.
        with patch.object(zipfile.os, 'sep', '\\'):
            with zipfile.ZipFile(self.yt) as z:
                info = z.infolist()[1]
                self.assertEqual(info.orig_filename, name)
                self.assertEqual(info.filename, 'a/evil.dll')
            with tempfile.TemporaryDirectory(dir=self.root) as stage:
                with self.assertRaisesRegex(ValueError, 'unsafe Windows archive path'):
                    runtime.unpack_windows_yt(self.yt, Path(stage))

    def test_windows_rejects_ambiguous_or_missing_exe(self):
        for names in (('python.dll',), ('yt-dlp.exe', 'nested/yt-dlp.exe')):
            with self.subTest(names=names):
                with zipfile.ZipFile(self.yt, 'w') as z:
                    for name in names:
                        z.writestr(name, b'fixture')
                with tempfile.TemporaryDirectory(dir=self.root) as stage:
                    with self.assertRaisesRegex(ValueError, 'expected one'):
                        runtime.unpack_windows_yt(self.yt, Path(stage))

    def test_unsupported_target_fails(self):
        with self.assertRaisesRegex(ValueError, 'unsupported'):
            runtime.prepare('ios-arm64', self.output, self.lock)


if __name__ == '__main__':
    unittest.main()
