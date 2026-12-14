"""Offline boundary tests; real pinned EJS and native JSC require device smoke."""
import importlib.util
import json
from pathlib import Path
from types import ModuleType, SimpleNamespace
import sys
import os
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    'ios_adapter', Path(__file__).resolve().parents[1] / 'ios' / 'embedded_extract.py')
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)


class IosAdapterTests(unittest.TestCase):
    def test_runtime_registration_and_restore(self):
        runtime = {'other': object()}
        providers = {'Other': object()}
        class JsRuntime:
            pass
        class EJSBaseJCP:
            PROVIDER_KEY = 'TuneHubJSC'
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
        native = SimpleNamespace(version=lambda: '1.0.0')
        before = runtime.copy(), providers.copy()
        with patch.dict(sys.modules, modules):
            with adapter.runtime_hooks(native, lambda provider, source: source):
                self.assertEqual(runtime['jsc']()._info(),
                                 ('jsc', '<system-jsc>', '1.0.0', (1, 0, 0)))
                provider = providers['TuneHubJSC']()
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

    def test_all_build_modes_reach_runtime_validation(self):
        script = Path(__file__).with_name('embed_ios_python.sh')
        # Run against an empty staged project with the real runtime pin reader,
        # so no generated framework, signing, or network operation is needed.
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            project = root / 'app/ios'
            project.mkdir(parents=True)
            (root / 'packages').symlink_to(script.resolve().parents[2])
            for configuration in ('Debug', 'Profile', 'Release'):
                with self.subTest(configuration=configuration):
                    result = subprocess.run(['bash', str(script.resolve())],
                        capture_output=True, text=True, env={**os.environ,
                            'CONFIGURATION': configuration,
                            'PROJECT_DIR': str(project),
                            'CODESIGNING_FOLDER_PATH': str(root / 'Runner.app')})
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn('prepare_ios_python.sh', result.stderr)
                    self.assertNotIn('debug-only', result.stderr)

    def test_worker_available_outside_debug_but_smoke_channel_is_not(self):
        root = Path(__file__).resolve().parents[3]
        native = (root / 'app/ios/Runner/TuneHubPython.m').read_text()
        worker = native[native.index('// The only page'):native.index('static PyObject *thPythonJSCTransport')]
        self.assertNotIn('#if DEBUG', worker)
        self.assertNotIn('#if !DEBUG', worker)
        self.assertIn('THWebWorkerJob', worker)
        swift = (root / 'app/ios/Runner/AppDelegate.swift').read_text()
        debug = swift.index('#if DEBUG')
        self.assertGreater(swift.index('dev.tunehub/python_smoke'), debug)
        self.assertLess(swift.index('dev.tunehub/media_extraction'), debug)
        self.assertLess(swift.index('dev.tunehub/python_smoke'), swift.index('#endif', debug))

    def test_native_uses_public_api_and_no_legacy_link(self):
        root = Path(__file__).resolve().parents[3]
        native = (root / 'app/ios/Runner/TuneHubPython.m').read_text()
        self.assertIn("loadSimulatedRequest:request response:response responseData:html", native)
        self.assertIn("callAsyncJavaScript:thWorkerPage arguments:", native)
        self.assertIn("new Worker(url)", native)
        self.assertIn("worker.terminate()", native)
        self.assertIn("connect-src 'none'", native)
        self.assertIn("nonPersistentDataStore", native)
        self.assertIn("webViewWebContentProcessDidTerminate:", native)
        self.assertIn("dispatch_semaphore_wait(job.done, deadline)", native)
        self.assertIn("atomic_store(&thWorkerQuarantined, true)", native)
        self.assertIn("PyEval_SaveThread()", native)
        self.assertNotIn("JSEvaluateScript", native)
        self.assertNotIn("JSGlobalContextCreateInGroup", native)
        self.assertNotIn('JSContextGroupSetExecutionTimeLimit', native)
        self.assertNotIn('quickjs.h', native)
        for config in ('Debug', 'Release'):
            text = (root / f'app/ios/Flutter/{config}.xcconfig').read_text()
            self.assertIn('-framework WebKit', text)
            self.assertNotIn('-lqjs', text)
        self.assertFalse(Path(__file__).with_name('prepare_ios_quickjs.sh').exists())


if __name__ == '__main__':
    unittest.main()
