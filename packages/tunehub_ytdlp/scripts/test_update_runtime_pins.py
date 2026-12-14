"""Offline regression tests for the build-host pin updater."""
import copy
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import update_runtime_pins as updater


class PinTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.path = Path(work.name) / 'runtime.lock.json'
        self.baseline = json.loads(updater.LOCK.read_text())
        self.baseline['yt_dlp_version'] = '2026.12.06'
        self.path.write_text(json.dumps(self.baseline))
        self.original = self.path.read_bytes()
        self.version = '2026.12.12'
        assets = {'yt-dlp.tar.gz'}
        assets.update(s['yt_dlp']['asset'] for s in self.baseline['targets'].values())
        self.sums = {asset: f'{i:064x}' for i, asset in enumerate(sorted(assets), 1)}
        self.release = {'tag_name': self.version, 'draft': False, 'prerelease': False}

    def update(self, **kwargs):
        with patch.object(updater.shutil, 'which', return_value='/fixture/gpg'), \
             patch.object(updater, 'gh_api', return_value=self.release), \
             patch.object(updater, 'upstream_checksums', return_value=self.sums):
            return updater.update(self.version, lock_path=self.path, **kwargs)

    def test_updates_every_target_without_other_pin_changes(self):
        self.assertTrue(self.update())
        actual = json.loads(self.path.read_text())
        expected = copy.deepcopy(self.baseline)
        expected['yt_dlp_version'] = self.version
        expected['mobile']['yt_dlp_source_sha256'] = self.sums['yt-dlp.tar.gz']
        for spec in expected['targets'].values():
            spec['yt_dlp']['sha256'] = self.sums[spec['yt_dlp']['asset']]
        self.assertEqual(actual, expected)
        original = self.path.read_bytes()
        self.assertFalse(self.update())
        self.assertEqual(self.path.read_bytes(), original)

    def test_missing_or_invalid_checksum_leaves_lock_unchanged(self):
        for value in (None, 'invalid'):
            with self.subTest(value=value):
                self.sums['yt-dlp.tar.gz'] = value
                with self.assertRaisesRegex(ValueError, 'checksum'):
                    self.update()
                self.assertEqual(self.path.read_bytes(), self.original)

    def test_dry_run(self):
        self.assertFalse(self.update(dry_run=True))
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_unstable_release_and_downgrade(self):
        self.release['prerelease'] = True
        with self.assertRaisesRegex(ValueError, 'stable'):
            self.update()
        self.version = '2026.12.05'
        with self.assertRaisesRegex(ValueError, 'downgrade'):
            self.update()
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_signature_failure_does_not_write(self):
        with patch.object(updater.shutil, 'which', return_value='/fixture/gpg'), \
             patch.object(updater, 'gh_api', return_value=self.release), \
             patch.object(updater, 'upstream_checksums', side_effect=subprocess.CalledProcessError(1, 'gpg')):
            with self.assertRaises(subprocess.CalledProcessError):
                updater.update(self.version, lock_path=self.path)
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_missing_gpg(self):
        with patch.object(updater.shutil, 'which', return_value=None):
            with self.assertRaisesRegex(ValueError, 'GnuPG'):
                updater.update(self.version, lock_path=self.path)
        self.assertEqual(self.path.read_bytes(), self.original)


if __name__ == '__main__':
    unittest.main()
