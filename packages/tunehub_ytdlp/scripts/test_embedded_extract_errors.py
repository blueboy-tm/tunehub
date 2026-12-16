"""Offline regression for sanitized embedded extraction failures."""
import importlib.util
import json
from pathlib import Path
import shutil
import sys
from tempfile import TemporaryDirectory
from types import ModuleType
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "embedded_extract", Path(__file__).resolve().parents[1] / "ios" / "embedded_extract.py")
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)


class ExtractionFailureTests(unittest.TestCase):
    def test_ios_inventory_reports_only_versions_matching_the_bundled_lock(self):
        observed = {'ytDlp': '2026.01.02', 'ejs': '1.2.3', 'jscAdapter': '1.0.0',
                    'python': '.'.join(map(str, sys.version_info[:3]))}
        pins = {'yt_dlp_version': observed['ytDlp'], 'ejs_version': observed['ejs'],
                'mobile': {'ios_jsc_adapter_version': observed['jscAdapter'],
                           'python_version': observed['python']}}
        modules = {name: ModuleType(name) for name in
                   ('yt_dlp', 'yt_dlp.version', 'yt_dlp_ejs', '_tunehub_jsc')}
        modules['yt_dlp.version'].__version__ = observed['ytDlp']
        modules['yt_dlp_ejs'].version = observed['ejs']
        modules['_tunehub_jsc'].version = lambda: observed['jscAdapter']
        modules['_tunehub_jsc'].eval = lambda source, timeout: '42'
        modules['_tunehub_jsc'].transport = lambda: 'webkit_worker'
        with TemporaryDirectory() as directory:
            bundle = Path(directory)
            shutil.copyfile(spec.origin, bundle / 'adapter.py')
            lock = bundle / 'tunehub_runtime.lock.json'

            def inventory():
                lock.write_text(json.dumps(pins), encoding='utf-8')
                ios_spec = importlib.util.spec_from_file_location(
                    'ios_adapter', bundle / 'adapter.py')
                ios_adapter = importlib.util.module_from_spec(ios_spec)
                with patch.object(sys, 'platform', 'ios'), patch.dict(sys.modules, modules):
                    ios_spec.loader.exec_module(ios_adapter)
                    return ios_adapter.ios_engine_versions()

            self.assertEqual(inventory(), {'ok': True, **observed})
            for key in ('yt_dlp_version', 'ejs_version', 'ios_jsc_adapter_version', 'python_version'):
                with self.subTest(key=key):
                    group = pins if key in pins else pins['mobile']
                    original = group[key]
                    group[key] = '9.9.9'
                    self.assertEqual(inventory(), {'ok': False, 'error': 'version_mismatch'})
                    group[key] = original

    def test_fixed_codes_and_no_raw_text(self):
        stats = {"js_calls": 0, "js_errors": 0, "js_exception": None}
        cases = [
            ("Sign in to confirm you are not a bot https://secret.example/token", None, "bot_confirmation"),
            ("This video is not available from your location due to geo restriction", None, "geo_restricted"),
            ("Sign in to access", None, "authentication_required"),
            ("Too many requests", 429, "rate_limited"),
            ("HTTP error", 403, "access_denied"),
            ("HTTP error", 503, "service_unavailable"),
            ("connection reset", None, "network_error"),
            ("certificate verify failed", None, "tls_error"),
            ("timed out", None, "network_timeout"),
            ("unknown https://secret.example/token", None, "engine_failed"),
            ("unable to download", None, "engine_failed"),
        ]
        for message, status, code in cases:
            exc = Exception(message)
            exc.status = status
            for diagnostics in (False, True):
                with self.subTest(code=code, diagnostics=diagnostics):
                    raw = adapter._failure_reply("extract", exc, stats, diagnostics)
                    payload = json.loads(raw)
                    self.assertEqual(payload["error"], code)
                    self.assertNotIn("secret.example", raw)
                    self.assertEqual("diagnostic" in payload, diagnostics)
        self.assertEqual(json.loads(adapter._failure_reply(
            "import", Exception("sign in"), stats))["error"], "engine_failed")
        self.assertEqual(json.loads(adapter._failure_reply(
            "extract", Exception("unknown"), {**stats, "js_errors": 1}))["error"],
            "javascript_runtime_error")
        self.assertEqual(json.loads(adapter._failure_reply(
            "encode", ValueError("Out of range float values"), stats))["error"], "invalid_json")


if __name__ == "__main__":
    unittest.main()
