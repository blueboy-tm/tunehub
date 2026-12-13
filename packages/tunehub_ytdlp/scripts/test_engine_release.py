"""Offline release-format and trust-boundary tests."""
import base64
import hashlib
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch

import engine_release as release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def tree(self):
        root = self.root / 'runtime'
        root.mkdir()
        files = {'yt-dlp': b'inert test executable', 'deno': b'inert deno'}
        for name, data in files.items():
            (root / name).write_bytes(data)
        manifest = {'schema': 1, 'target': 'linux-x64', 'yt_dlp_version': '2026.12.12',
                    'deno_version': '2.9.9', 'ejs_version': '0.9.0',
                    'files': {name: hashlib.sha256(data).hexdigest() for name, data in files.items()}}
        (root / 'manifest.json').write_bytes(release.canonical(manifest))
        return root

    def test_stable_sequence_is_monotonic(self):
        self.assertLess(release.sequence('2026.12.06'), release.sequence('2026.12.12'))
        self.assertLess(release.sequence('2026.12.12'), release.sequence('2026.12.12.1'))
        self.assertLess(release.sequence('2026.12.31.9999'), release.sequence('2027.01.01'))
        for bad in ('2026.13.01', '2026.12.12-nightly', '../2026.12.12'):
            with self.assertRaises(ValueError):
                release.sequence(bad)

    def test_signed_checksum_list_is_strict(self):
        sha = 'a' * 64
        self.assertEqual(release.checksum_map(f'{sha}  yt-dlp.tar.gz\n'), {'yt-dlp.tar.gz': sha})
        for bad in (f'{sha}  file\n{sha}  file\n', 'not a checksum', f'{sha} file'):
            with self.assertRaises(ValueError):
                release.checksum_map(bad)

    def test_ustar_matches_client_header_and_order(self):
        root = self.tree()
        a, b = self.root / 'a.tar', self.root / 'b.tar'
        template = release.pack_desktop(root, a, 'linux-x64')
        self.assertEqual(template, release.pack_desktop(root, b, 'linux-x64'))
        self.assertEqual(a.read_bytes(), b.read_bytes())
        raw = a.read_bytes()
        self.assertEqual(raw[257:265], b'ustar\x0000')
        self.assertEqual(raw[156], ord('0'))
        self.assertEqual(raw[:100].rstrip(b'\0'), b'manifest.json')
        self.assertEqual(template['archive_bytes'], len(raw))
        self.assertEqual(template['archive_sha256'], hashlib.sha256(raw).hexdigest())
        with tarfile.open(a, 'r:') as tar:
            self.assertEqual(tar.getnames(), ['manifest.json', 'deno', 'yt-dlp'])
            self.assertTrue(all(item.isfile() for item in tar))
        self.assertEqual(template, release.desktop_template(a, 'linux-x64'))

    def test_rejects_tree_tampering_and_extra_files(self):
        root = self.tree()
        (root / 'extra').write_text('extra')
        with self.assertRaisesRegex(ValueError, 'inventory'):
            release.pack_desktop(root, self.root / 'extra.tar', 'linux-x64')
        (root / 'extra').unlink()
        (root / 'yt-dlp').write_text('tampered')
        with self.assertRaisesRegex(ValueError, 'digest'):
            release.pack_desktop(root, self.root / 'tampered.tar', 'linux-x64')

    def test_rejects_archive_tampering(self):
        archive = self.root / 'candidate.tar'
        release.pack_desktop(self.tree(), archive, 'linux-x64')
        raw = bytearray(archive.read_bytes())
        offset = raw.index(b'inert test executable')
        raw[offset] ^= 1
        archive.write_bytes(raw)
        with self.assertRaisesRegex(ValueError, 'digest'):
            release.desktop_template(archive, 'linux-x64')

    def test_rejects_unsafe_names(self):
        for name in ('../x', '/x', 'CON.txt', 'a\\b', 'a./b', 'a/../x', 'é'):
            with self.assertRaises(ValueError):
                release.portable(name)
        sha = 'a' * 64
        for files in ({'A': sha, 'a': sha}, {'a': sha, 'a/b': sha}):
            with self.assertRaises(ValueError):
                release.manifest_paths({'target': 'linux-x64', 'schema': 1, 'files': files}, 'linux-x64')

    def test_index_binds_exact_inventory_and_bytes(self):
        root = self.root / 'candidate'
        root.mkdir()
        files = {}
        for name in release.expected_files():
            target = root / name
            target.parent.mkdir(exist_ok=True)
            target.write_bytes(name.encode())
            files[name] = release.digest(target)
        index = {'schema': 1, 'version': '2026.12.12', 'sequence': release.sequence('2026.12.12'), 'files': files}
        (root / 'index.json').write_bytes(release.canonical(index))
        digest = release.digest(root / 'index.json')
        self.assertEqual(release.verify_index(root, digest), index)
        with self.assertRaises(ValueError):
            release.verify_index(root, '0' * 64)
        (root / 'android/engine.zip').write_text('changed')
        with self.assertRaisesRegex(ValueError, 'file digest'):
            release.verify_index(root, digest)

    def test_detached_ed25519_and_separate_trust_domains(self):
        a, b = self.root / 'a.pem', self.root / 'b.pem'
        for key in (a, b):
            subprocess.run(['openssl', 'genpkey', '-algorithm', 'Ed25519', '-out', str(key)], check=True, capture_output=True)
        pub_a, pub_b = release.openssl_public(a), release.openssl_public(b)
        encoded_a = base64.b64encode(pub_a[len(release.SPKI):]).decode()
        encoded_b = base64.b64encode(pub_b).decode()
        with patch.dict(os.environ, {'TUNEHUB_DESKTOP_PUBLIC_KEY': encoded_a, 'TUNEHUB_ANDROID_PUBLIC_KEY': encoded_b}):
            self.assertEqual(release.public_keys(), (pub_a, pub_b))
        with patch.dict(os.environ, {'TUNEHUB_DESKTOP_PUBLIC_KEY': encoded_a, 'TUNEHUB_ANDROID_PUBLIC_KEY': base64.b64encode(pub_a).decode()}):
            with self.assertRaises(ValueError):
                release.public_keys()
        meta = self.root / 'runtime.json'
        meta.write_bytes(release.canonical({'test': True}))
        sig = self.root / 'runtime.sig'
        release.sign_file(a, meta, sig)
        self.assertEqual(sig.stat().st_size, 64)
        release.verify_file(pub_a, meta, sig)
        with self.assertRaises(subprocess.CalledProcessError):
            release.verify_file(pub_b, meta, sig)
        meta.write_bytes(release.canonical({'test': False}))
        with self.assertRaises(subprocess.CalledProcessError):
            release.verify_file(pub_a, meta, sig)


if __name__ == '__main__':
    unittest.main()
