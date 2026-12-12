"""Offline tests for evaluation; no real media requests or binaries."""
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import evaluate_quickjs as evaluation


def audio(**changes):
    return {'format_id': '251', 'protocol': 'https', 'ext': 'webm',
            'vcodec': 'none', 'acodec': 'opus', 'url': 'https://example.test/a?secret=1', **changes}


class EvaluationTests(unittest.TestCase):
    def test_signature_ignores_expiring_url_and_secrets(self):
        a = evaluation.format_signature({'formats': [audio()]})
        b = evaluation.format_signature({'formats': [audio(url='https://example.test/b?secret=2',
                                                           http_headers={'Cookie': 'secret'})]})
        self.assertEqual(a, b)
        self.assertNotIn('secret', repr(a))

    def test_filter_matches_app_and_keeps_unknown_hls_audio(self):
        signature = evaluation.format_signature({'formats': [
            audio(protocol='m3u8_native', acodec=None),
            audio(protocol='mhtml'), audio(vcodec='none', acodec='none'),
            audio(url='file:///tmp/audio'), audio(url='https://user:pass@example.test/a'),
        ]})
        self.assertEqual(sum(signature.values()), 1)

    def test_duplicate_format_ids_and_codec_differences(self):
        a = evaluation.format_signature({'formats': [audio(), audio()]})
        b = evaluation.format_signature({'formats': [audio(), audio(acodec='aac')]})
        comparison = evaluation.compare_round(({'ok': True, 'media_id': 'a'}, a),
                                             ({'ok': True, 'media_id': 'a'}, b))
        self.assertFalse(comparison['same_formats'])
        self.assertEqual(comparison['only_deno'][0]['count'], 1)
        self.assertEqual(comparison['only_quickjs'][0]['format']['acodec'], 'aac')

    def test_solver_failure_and_different_identity_fail_comparison(self):
        sig = evaluation.format_signature({'formats': [audio()]})
        a = ({'ok': True, 'media_id': 'a'}, sig)
        self.assertFalse(evaluation.compare_round(a, ({'ok': False, 'media_id': 'a'}, sig))['same_formats'])
        self.assertFalse(evaluation.compare_round(a, ({'ok': True, 'media_id': 'b'}, sig))['same_formats'])
        self.assertTrue(evaluation.compare_round(a, a)['same_formats'])

    def test_warning_categories_do_not_leak_raw_text(self):
        self.assertEqual(evaluation.warning_summary('WARNING: ffmpeg not found\nWARNING: [jsc] challenge failed secret\nWARNING: private URL\n'),
                         {'ffmpeg_missing': 1, 'javascript_warning': 1, 'other_warning': 1})

    @unittest.skipUnless(os.name == 'posix', 'POSIX executable permissions')
    def test_prepared_qjs_hash_and_executable(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            fixture = root / 'asset'
            fixture.write_bytes(b'fake qjs')
            lock = {'schema': 1, 'version': 'test', 'targets': {'linux-x64': {
                'asset': 'qjs-linux-x86_64', 'sha256': evaluation.digest(fixture)}}}
            with patch.object(evaluation, 'verified_asset', return_value=fixture):
                qjs = evaluation.prepare_qjs(root / 'eval', 'linux-x64', lock)
                self.assertEqual(qjs.read_bytes(), b'fake qjs')
                self.assertEqual(qjs.stat().st_mode & 0o777, 0o755)
                fixture.write_bytes(b'bad')
                with self.assertRaisesRegex(ValueError, 'SHA-256'):
                    evaluation.prepare_qjs(root / 'eval', 'linux-x64', lock)
                self.assertEqual(qjs.read_bytes(), b'fake qjs')

    @unittest.skipUnless(os.name == 'posix', 'POSIX shebang fixture')
    def test_actual_subprocess_fixture(self):
        self._check_subprocess_fixture()

    @unittest.skipUnless(os.name == 'posix', 'POSIX shebang fixture')
    def test_macos_subprocess_does_not_use_gnu_time(self):
        with patch.object(evaluation.platform, 'system', return_value='Darwin'), \
                patch.object(evaluation.subprocess, 'Popen',
                             wraps=evaluation.subprocess.Popen) as popen:
            self._check_subprocess_fixture()
            self.assertNotEqual(popen.call_args.args[0][0], '/usr/bin/time')

    def _check_subprocess_fixture(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            fixture = root / 'yt-dlp'
            fixture.write_text('#!/usr/bin/python3\nimport json,sys\n'
                               'engine = sys.argv[sys.argv.index("--js-runtimes")+1].split(":",1)[0]\n'
                               'print(f"[youtube] [jsc:{engine}] Solving JS challenges", file=sys.stderr)\n'
                               'print(f"[debug] [youtube] [jsc:{engine}] source: python package", file=sys.stderr)\n'
                               'print(' + repr(json.dumps({'id': 'a', 'formats': [audio()]})) + ')\n')
            fixture.chmod(0o755)
            a, sig = evaluation.run_once(root, 'quickjs', root / 'qjs', 'https://youtu.be/test', 10, True)
            self.assertTrue(a['ok'], a)
            self.assertTrue(a['solver_observed'])
            self.assertEqual(sum(sig.values()), 1)
            self.assertNotIn('secret', repr(a))

    def test_reject_unrelated_urls(self):
        for url in ('http://youtube.com/watch?v=a', 'https://evil.test/a', 'https://user@youtube.com/a'):
            with self.assertRaises(ValueError):
                evaluation.safe_url(url)


if __name__ == '__main__':
    unittest.main()
