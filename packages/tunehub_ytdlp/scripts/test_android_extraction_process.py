"""Host-only wiring checks for Android extraction process isolation."""
from pathlib import Path
import ast
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[3]
APP = ROOT / 'app/android/app/src/main'
NATIVE = APP / 'kotlin/dev/tunehub/app'
ANDROID = '{http://schemas.android.com/apk/res/android}'


class AndroidExtractionProcessTests(unittest.TestCase):
    def test_private_service(self):
        manifest = ET.parse(APP / 'AndroidManifest.xml')
        services = manifest.findall('./application/service')
        service = next(item for item in services
                       if item.get(ANDROID + 'name') == '.ExtractionService')
        self.assertEqual(service.get(ANDROID + 'process'), ':extraction')
        self.assertEqual(service.get(ANDROID + 'exported'), 'false')
        self.assertNotEqual(service.get(ANDROID + 'isolatedProcess'), 'true')

    def test_main_routes_all_engine_operations(self):
        main = (NATIVE / 'MainActivity.kt').read_text()
        self.assertNotIn('TuneHubPython.', main)
        self.assertNotIn('ModularEngineStore.', main)
        self.assertNotIn('ModularEngineUpdates.', main)
        self.assertNotIn('loadLibrary(', main)
        for domain in ('extract', 'update', 'smoke', 'fixture'):
            self.assertIn('"' + domain + '"', main)
        self.assertIn('ExtractionClient.request', main)
        for file in ('TuneHubPython.kt', 'ModularEngineStore.kt'):
            self.assertIn('ExtractionIpc.requireOwner(context)', (NATIVE / file).read_text())

    def test_pipe_deadline_and_gates(self):
        service = (NATIVE / 'ExtractionService.kt').read_text()
        client = (NATIVE / 'ExtractionClient.kt').read_text()
        protocol = (NATIVE / 'ExtractionIpc.kt').read_text()
        self.assertIn('Process.killProcess(Process.myPid())', service)
        self.assertIn('ScheduledThreadPoolExecutor', service)
        self.assertIn('message.sendingUid != Process.myUid()', service)
        self.assertIn('BuildConfig.ENGINE_CHANNEL == "test"', service)
        self.assertIn('ParcelFileDescriptor.createPipe()', client)
        self.assertIn('write.close()', client)
        self.assertIn('16 * 1024 * 1024', protocol)
        self.assertIn('input.readFully(bytes)', protocol)
        self.assertIn('NATIVE_DEADLINE_MS = 50_000L', protocol)
        self.assertIn('NATIVE_CLIENT_MS = 57_000L', protocol)
        self.assertNotIn('File.createTempFile', client)

    def test_emulator_fixture_parses_and_checks_main_survival(self):
        harness = (ROOT / 'app/tool/android_modular_engine_smoke.py').read_text()
        ast.parse(harness)
        self.assertIn("device.command('terminate')", harness)
        self.assertIn("device.command('deadline', timeout=70)", harness)
        self.assertIn("after['mainPid'] == before['mainPid']", harness)
        self.assertIn("after['workerPid'] != before['workerPid']", harness)

    def test_reload_drains_and_waits_for_binder_death(self):
        service = (NATIVE / 'ExtractionService.kt').read_text()
        client = (NATIVE / 'ExtractionClient.kt').read_text()
        self.assertIn('!startupFinished.get() || admitted.get() != 0', service)
        self.assertIn('snapshot["restartRequired"] == true', service)
        self.assertIn('if (pending.values.any { it.sent }) return', client)
        self.assertIn('service.linkToDeath(recipient, 0)', client)
        self.assertIn('if (binder.isBinderAlive)', client)
        self.assertIn('control(switching, "activationStatus")', client)
        self.assertIn('!switching.recovering', client)
        self.assertIn('call.method in setOf("install", "rollback", "restore", "reload")', client)
        harness = (ROOT / 'app/tool/android_modular_engine_smoke.py').read_text()
        self.assertIn("device.command('stageReload', timeout=150)", harness)
        self.assertIn("switched['mainPid'] == old['mainPid']", harness)
        self.assertIn("switched['workerPid'] != old['workerPid']", harness)
        self.assertIn("Native call was interrupted", harness)


if __name__ == '__main__':
    unittest.main()
