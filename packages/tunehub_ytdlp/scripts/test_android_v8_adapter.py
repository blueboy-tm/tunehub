"""Offline boundary tests; real pinned EJS and native V8 require device smoke."""
import importlib.util
import json
from pathlib import Path
from types import ModuleType, SimpleNamespace
import sys
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    'android_adapter', Path(__file__).resolve().parents[1] / 'android' / 'embedded_extract.py')
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)


class AndroidAdapterTests(unittest.TestCase):
    def test_runtime_registration_and_restore(self):
        runtime = {'other': object()}
        providers = {'Other': object()}
        class JsRuntime:
            pass
        class EJSBaseJCP:
            PROVIDER_KEY = 'TuneHubV8'
        class BuiltinIEContentProvider:
            pass
        def register(provider):
            providers[provider.PROVIDER_KEY] = provider
        modules = {}
        for name, attrs in {
            'yt_dlp.globals': {'supported_js_runtimes': SimpleNamespace(value=runtime)},
            'yt_dlp.utils._jsruntime': {'JsRuntime': JsRuntime,
                                       'JsRuntimeInfo': lambda *a: a},
            'yt_dlp.extractor.youtube.jsc._builtin.ejs': {'EJSBaseJCP': EJSBaseJCP},
            'yt_dlp.extractor.youtube.jsc._registry': {'_jsc_providers': SimpleNamespace(value=providers)},
            'yt_dlp.extractor.youtube.jsc.provider': {'register_provider': register},
            'yt_dlp.extractor.youtube.pot._provider': {'BuiltinIEContentProvider': BuiltinIEContentProvider},
        }.items():
            modules[name] = ModuleType(name)
            vars(modules[name]).update(attrs)
        native = SimpleNamespace(version=lambda: '6.0.2')
        before = runtime.copy(), providers.copy()
        with patch.dict(sys.modules, modules):
            with adapter.runtime_hooks(native, lambda provider, source: source):
                self.assertEqual(runtime['v8']()._info(),
                                 ('v8', '<embedded-javet>', '6.0.2', (6, 0, 2)))
                provider = providers['TuneHubV8']()
                self.assertEqual(provider._run_js_runtime('fixed'), 'fixed')
                with self.assertRaisesRegex(ValueError, 'collision'):
                    with adapter.runtime_hooks(native, None):
                        self.fail('nested registration accepted')
            self.assertEqual((runtime, providers), before)
            with self.assertRaisesRegex(RuntimeError, 'fixture'):
                with adapter.runtime_hooks(native, None):
                    raise RuntimeError('fixture')
            self.assertEqual((runtime, providers), before)

    def test_source_and_sanitized_errors(self):
        self.assertEqual(adapter._source('https://music.youtube.com/watch?v=example'), 'YT')
        self.assertEqual(adapter._source('https://soundcloud.com/example/track'), 'SC')
        for source in ('http://youtube.com/', 'https://youtube.com.evil.example/',
                       'https://user:pass@youtube.com/', 'https://youtube.com:123/'):
            self.assertIsNone(adapter._source(source))
            self.assertEqual(json.loads(adapter.extract_json(source))['error'],
                             'unsupported_source')
        stats = {'js_calls': 1, 'js_errors': 1, 'js_exception': 'RuntimeError'}
        raw = adapter._failure_reply('extract', RuntimeError('secret.example/token'), stats, True)
        self.assertEqual(json.loads(raw)['error'], 'javascript_runtime_error')
        self.assertNotIn('secret.example', raw)

    def test_console_contract_and_limit(self):
        observed = []
        def evaluate(source, timeout):
            observed.append((source, timeout))
            return '{"ok":true}'
        self.assertEqual(adapter.evaluate_output(SimpleNamespace(eval=evaluate), 'fixed'),
                         '{"ok":true}')
        self.assertEqual(observed[0][1], 30000)
        self.assertIn('fixed', observed[0][0])
        self.assertIn('Expected one EJS result', observed[0][0])


if __name__ == '__main__':
    unittest.main()
