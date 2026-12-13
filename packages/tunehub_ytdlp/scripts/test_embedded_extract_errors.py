"""Offline regression for sanitized embedded extraction failures."""
import importlib.util
import json
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location(
    "embedded_extract", Path(__file__).resolve().parents[1] / "ios" / "embedded_extract.py")
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)


class ExtractionFailureTests(unittest.TestCase):
    def test_fixed_codes_and_no_raw_text(self):
        stats = {"js_calls": 0, "js_errors": 0, "js_exception": None}
        cases = [
            ("Sign in to confirm you are not a bot https://secret.example/token", None, "bot_confirmation"),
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
