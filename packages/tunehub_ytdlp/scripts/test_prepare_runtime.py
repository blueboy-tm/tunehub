"""Offline fixture tests; no real binaries or network requests."""
import json
from pathlib import Path
import shutil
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

    def test_unsupported_target_fails(self):
        with self.assertRaisesRegex(ValueError, 'unsupported'):
            runtime.prepare('ios-arm64', self.output, self.lock)


if __name__ == '__main__':
    unittest.main()
