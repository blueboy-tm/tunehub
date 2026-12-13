"""Offline fixtures for the macOS candidate; no Apple tools or downloads."""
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


class MacRuntimeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.yt = self.root / 'yt.zip'
        with zipfile.ZipFile(self.yt, 'w') as z:
            self.add_member(z, 'yt-dlp_macos', b'fake yt', 0o755)
            self.add_member(z, '_internal/Python.framework/Versions/3.14/Python', b'fake dylib', 0o755)
            self.add_member(z, '_internal/certifi/cacert.pem', b'fake cert', 0o644)
        self.assets = {'yt.zip': self.yt}
        for arch in ('arm64', 'x64'):
            path = self.root / f'{arch}.zip'
            with zipfile.ZipFile(path, 'w') as z:
                z.writestr('deno', arch.encode())
            self.assets[path.name] = path
        self.lock = {'schema': 1, 'yt_dlp_version': 'test', 'deno_version': 'test', 'targets': {}}
        for target, archs in [('macos-arm64', ['arm64']), ('macos-x64', ['x64']), ('macos-universal', ['arm64', 'x64'])]:
            self.lock['targets'][target] = {'yt_dlp': self.spec('yt.zip'),
                'denos': {f'deno-{arch}': self.spec(f'{arch}.zip') for arch in archs}}
        self.output = self.root / 'build with spaces' / 'runtime'

    def spec(self, name):
        return {'asset': name, 'sha256': runtime.digest(self.assets[name])}

    @staticmethod
    def add_member(archive, name, data, mode):
        info = zipfile.ZipInfo(name)
        info.create_system = 3
        info.external_attr = (stat.S_IFREG | mode) << 16
        archive.writestr(info, data)

    def download(self, url, dest):
        shutil.copyfile(self.assets[url.rsplit('/', 1)[1]], dest)

    def prepare(self, target):
        with patch.object(runtime, 'download', side_effect=self.download):
            runtime.prepare(target, self.output, self.lock)
        return json.loads((self.output / 'manifest.json').read_text())

    def test_architecture_sets_and_permissions(self):
        for target, names in [('macos-universal', {'deno-arm64', 'deno-x64'}),
                              ('macos-arm64', {'deno-arm64'}), ('macos-x64', {'deno-x64'})]:
            with self.subTest(target=target):
                manifest = self.prepare(target)
                self.assertEqual(manifest['target'], target)
                self.assertEqual(manifest['schema'], 2)
                self.assertEqual(manifest['yt_dlp_executable'], 'yt-dlp/yt-dlp_macos')
                self.assertEqual({n for n in manifest['files'] if n.startswith('deno-')}, names)
                self.assertEqual({p.name for p in self.output.glob('deno-*')}, names)
                self.assertEqual(manifest['files'], {n: h for n,h in runtime.tree_files(self.output).items() if n != 'manifest.json'})
                if os.name != 'nt':
                    self.assertEqual(stat.S_IMODE((self.output / 'yt-dlp/_internal/certifi/cacert.pem').stat().st_mode), 0o644)
                    self.assertEqual(stat.S_IMODE((self.output / 'yt-dlp/yt-dlp_macos').stat().st_mode), 0o755)

    def test_cache_repair(self):
        with patch.object(runtime, 'download', side_effect=self.download) as dl:
            runtime.prepare('macos-universal', self.output, self.lock)
            (self.output / 'yt-dlp/_internal/certifi/cacert.pem').write_bytes(b'corrupt')
            (self.output / 'yt-dlp/extra').write_bytes(b'extra')
            runtime.prepare('macos-universal', self.output, self.lock)
            self.assertEqual(dl.call_count, 3)
        self.assertFalse((self.output / 'yt-dlp/extra').exists())
        self.assertEqual((self.output / 'yt-dlp/_internal/certifi/cacert.pem').read_bytes(), b'fake cert')

    def test_wrong_architecture_set_rejected(self):
        del self.lock['targets']['macos-universal']['denos']['deno-x64']
        with self.assertRaisesRegex(ValueError, 'architecture set'):
            self.prepare('macos-universal')

    def test_archive_symlink_and_traversal_rejected(self):
        for name in ('../outside', 'a/../outside', 'a\\outside', 'link'):
            with self.subTest(name=name):
                with zipfile.ZipFile(self.yt, 'w') as z:
                    self.add_member(z, 'yt-dlp_macos', b'fake', 0o755)
                    info = zipfile.ZipInfo(name)
                    info.filename = name
                    info.create_system = 3
                    info.external_attr = ((stat.S_IFLNK if name == 'link' else stat.S_IFREG) | 0o755) << 16
                    z.writestr(info, b'outside')
                self.lock['targets']['macos-arm64']['yt_dlp'] = self.spec('yt.zip')
                with self.assertRaises(ValueError):
                    self.prepare('macos-arm64')
                self.assertFalse((self.output / 'manifest.json').exists())


if __name__ == '__main__':
    unittest.main()
