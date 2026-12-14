"""Offline tests for pinned iOS trust material and native TLS wiring."""
import hashlib
import json
from pathlib import Path
import ssl
import tempfile
import unittest
import zipfile

from install_ios_certifi import install

ROOT = Path(__file__).resolve().parents[3]
VERSION = '1.0.0'


class IosCertifiTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.wheel = self.root / 'fixture.whl'
        self.site = self.root / 'site-packages'

    def fixture(self, pem, extra=None, license=True):
        with zipfile.ZipFile(self.wheel, 'w') as archive:
            archive.writestr('certifi/__init__.py', '')
            archive.writestr('certifi/core.py', '')
            archive.writestr('certifi/cacert.pem', pem)
            archive.writestr(f'certifi-{VERSION}.dist-info/METADATA', f'Version: {VERSION}\n')
            if license:
                archive.writestr(f'certifi-{VERSION}.dist-info/licenses/LICENSE', 'fixture')
            if extra:
                archive.writestr(extra, 'fixture')
        return hashlib.sha256(self.wheel.read_bytes()).hexdigest()

    def test_hash_mismatch_and_invalid_members(self):
        digest = self.fixture('invalid')
        self.wheel.write_bytes(self.wheel.read_bytes() + b'changed')
        with self.assertRaisesRegex(ValueError, 'SHA-256'):
            install(self.wheel, digest, VERSION, self.site)
        self.assertFalse(self.site.exists())
        digest = self.fixture('invalid', 'certifi/../../escape')
        with self.assertRaisesRegex(ValueError, 'member'):
            install(self.wheel, digest, VERSION, self.site)
        self.assertFalse((self.root / 'escape').exists())
        self.assertFalse((self.site / 'certifi').exists())

    def test_invalid_pem_and_missing_license(self):
        digest = self.fixture('not a certificate')
        with self.assertRaises(ssl.SSLError):
            install(self.wheel, digest, VERSION, self.site)
        digest = self.fixture('not a certificate', license=False)
        with self.assertRaisesRegex(ValueError, 'license'):
            install(self.wheel, digest, VERSION, self.site)
        self.assertFalse((self.site / 'certifi').exists())

    def test_valid_ca_fixture_and_incremental_cleanup(self):
        # Use a host root only as synthetic offline fixture input, never as
        # a production trust source. No network or host CA export in the app.
        roots = ssl.create_default_context().get_ca_certs(binary_form=True)
        if not roots:
            self.skipTest('Host fixture CA unavailable')
        pem = ssl.DER_cert_to_PEM_cert(roots[0])
        digest = self.fixture(pem)
        old = self.site / 'certifi-old.dist-info'
        old.mkdir(parents=True)
        (old / 'old').write_text('stale')
        (self.site / 'unrelated').write_text('preserved')
        install(self.wheel, digest, VERSION, self.site)
        self.assertFalse(old.exists())
        self.assertEqual((self.site / 'unrelated').read_text(), 'preserved')
        ca = self.site / 'certifi/cacert.pem'
        self.assertEqual(ca.read_text(), pem)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.load_verify_locations(cafile=str(ca))
        self.assertGreater(context.cert_store_stats()['x509_ca'], 0)
        self.assertTrue(context.check_hostname)
        self.assertEqual(context.verify_mode, ssl.CERT_REQUIRED)

    def test_native_wiring_and_build_pin(self):
        lock = json.loads((ROOT / 'packages/tunehub_ytdlp/lib/runtime.lock.json').read_text())['mobile']
        self.assertRegex(lock['ios_certifi_wheel_sha256'], r'^[a-f0-9]{64}$')
        self.assertTrue(lock['ios_certifi_wheel_url'].startswith('https://files.pythonhosted.org/'))
        native = (ROOT / 'app/ios/Runner/TuneHubPython.m').read_text()
        self.assertLess(native.index('setenv("SSL_CERT_FILE"'), native.index('Py_PreInitialize(&pre)'))
        self.assertIn('site-packages/certifi/cacert.pem', native)
        self.assertIn("ctx.cert_store_stats()['x509_ca'] <= 0", native)
        self.assertIn('ctx.verify_mode != ssl.CERT_REQUIRED or not ctx.check_hostname', native)
        embed = (Path(__file__).with_name('embed_ios_python.sh')).read_text()
        self.assertIn('install_ios_certifi.py', embed)
        self.assertIn('ios_certifi_wheel_sha256', embed)


if __name__ == '__main__':
    unittest.main()
