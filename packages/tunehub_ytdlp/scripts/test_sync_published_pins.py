"""Offline tests for approved publication lock handoff."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import sync_published_pins as sync
from update_runtime_pins import updated_lock


class PublishedPinTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.lock = self.root / 'runtime.lock.json'
        self.baseline = json.loads(sync.LOCK.read_text())
        self.baseline['yt_dlp_version'] = '2026.12.06'
        self.lock.write_text(json.dumps(self.baseline))
        self.original = self.lock.read_bytes()
        self.version = '2026.12.12'
        assets = {'yt-dlp.tar.gz'}
        assets.update(s['yt_dlp']['asset'] for s in self.baseline['targets'].values())
        self.sums = {asset: f'{i:064x}' for i, asset in enumerate(sorted(assets), 1)}
        self.reviewed = updated_lock(self.baseline, self.version, self.sums)
        self.artifact = self.root / 'signed'
        self.artifact.mkdir()
        self.write_reviewed()
        self.digest = 'a' * 64

    def write_reviewed(self):
        (self.artifact / 'reviewed-lock.json').write_text(json.dumps(self.reviewed))

    def apply(self, **kwargs):
        with patch.object(sync, 'verify_index', return_value={'version': self.version}) as verify, \
             patch.object(sync, 'upstream_checksums', return_value=self.sums):
            result = sync.apply(self.artifact, self.digest, self.lock, **kwargs)
            verify.assert_called_once_with(self.artifact, self.digest, signed=True)
            return result

    def test_check_only_then_apply_then_noop(self):
        self.assertFalse(self.apply(check_only=True))
        self.assertEqual(self.lock.read_bytes(), self.original)
        self.assertTrue(self.apply())
        self.assertEqual(json.loads(self.lock.read_text()), self.reviewed)
        after = self.lock.read_bytes()
        self.assertFalse(self.apply())
        self.assertEqual(self.lock.read_bytes(), after)

    def test_unrelated_pin_change_rejected(self):
        self.reviewed['ejs_version'] = '99.0.0'
        self.write_reviewed()
        with self.assertRaisesRegex(ValueError, 'unrelated pins'):
            self.apply()
        self.assertEqual(self.lock.read_bytes(), self.original)

    def test_modified_source_hash_rejected(self):
        self.reviewed['mobile']['yt_dlp_source_sha256'] = 'f' * 64
        self.write_reviewed()
        with self.assertRaisesRegex(ValueError, 'checksums'):
            self.apply()
        self.assertEqual(self.lock.read_bytes(), self.original)

    def test_bad_artifact_rejected_before_write(self):
        with patch.object(sync, 'verify_index', side_effect=ValueError('bad digest')):
            with self.assertRaisesRegex(ValueError, 'bad digest'):
                sync.apply(self.artifact, self.digest, self.lock)
        self.assertEqual(self.lock.read_bytes(), self.original)

    def test_newer_local_lock_not_downgraded(self):
        self.baseline['yt_dlp_version'] = '2026.12.13'
        self.lock.write_text(json.dumps(self.baseline))
        before = self.lock.read_bytes()
        with self.assertRaisesRegex(ValueError, 'downgrade'):
            self.apply()
        self.assertEqual(self.lock.read_bytes(), before)


if __name__ == '__main__':
    unittest.main()
