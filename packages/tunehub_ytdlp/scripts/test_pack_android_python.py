"""Offline coverage of the production archive packer using synthetic files."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile

PACKER = Path(__file__).with_name('pack_android_python.py')
REQUIRED = (
    'encodings/__init__.py', 'ssl.py', 'hashlib.py', 'sqlite3/__init__.py',
    'lib-dynload/_ssl.cpython-314-x86_64-linux-android.so',
    'lib-dynload/_testcapi.cpython-314-x86_64-linux-android.so',
    'site-packages/yt_dlp/__init__.py',
    'site-packages/yt_dlp/test/fixture.py',
    'site-packages/yt_dlp_ejs/__init__.py',
    'site-packages/yt_dlp_ejs-0.9.0.dist-info/METADATA',
    'site-packages/tunehub_soundcloud_smoke.py',
    'site-packages/tunehub_quickjs_smoke.py',
    'site-packages/tunehub_embedded_extract.py',
    'site-packages/tunehub_ejs_smoke.py',
    'site-packages/tunehub_ytdlp_licenses/QUICKJS-LICENSE.txt',
    'LICENSE.txt',
)
EXCLUDED = ('test/certdata/fixture.pem', 'idlelib/a.py',
            'turtledemo/a.py', 'ensurepip/_bundled/pip.whl')


class PackTests(unittest.TestCase):
    def test_trim_full_determinism_and_hash(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            prefix = root / 'prefix'
            stdlib = prefix / 'lib/python3.14'
            for name in REQUIRED + EXCLUDED + ('__pycache__/a.pyc',):
                path = stdlib / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(name.encode())
            assets = root / 'assets'
            assets.mkdir()

            def pack(mode):
                subprocess.run([sys.executable, str(PACKER), str(prefix), str(assets)],
                               env={**os.environ, 'TUNEHUB_ANDROID_PYTHON_TRIM': mode},
                               check=True, capture_output=True)
                raw = (assets / 'runtime.zip').read_bytes()
                self.assertEqual(hashlib.sha256(raw).hexdigest(),
                                 (assets / 'runtime.sha256').read_text().strip())
                with zipfile.ZipFile(assets / 'runtime.zip') as z:
                    self.assertIsNone(z.testzip())
                    names = {n.removeprefix('lib/python3.14/') for n in z.namelist()}
                    for name in names:
                        self.assertEqual(z.read('lib/python3.14/' + name),
                                         (stdlib / name).read_bytes())
                return raw, names

            trimmed, names = pack('1')
            self.assertEqual(names, set(REQUIRED))
            self.assertEqual(trimmed, pack('1')[0])
            full, names = pack('0')
            self.assertEqual(names, set(REQUIRED + EXCLUDED))
            self.assertLess(len(trimmed), len(full))
            self.assertTrue(all((stdlib / n).is_file() for n in REQUIRED + EXCLUDED))
            invalid = subprocess.run([sys.executable, str(PACKER), str(prefix), str(assets)],
                                     env={**os.environ, 'TUNEHUB_ANDROID_PYTHON_TRIM': 'bad'},
                                     capture_output=True)
            self.assertNotEqual(invalid.returncode, 0)
            self.assertEqual(full, (assets / 'runtime.zip').read_bytes())
            (stdlib / 'encodings/__init__.py').unlink()
            missing = subprocess.run([sys.executable, str(PACKER), str(prefix), str(assets)],
                                     env={**os.environ, 'TUNEHUB_ANDROID_PYTHON_TRIM': '1'},
                                     capture_output=True)
            self.assertNotEqual(missing.returncode, 0)


if __name__ == '__main__':
    unittest.main()
