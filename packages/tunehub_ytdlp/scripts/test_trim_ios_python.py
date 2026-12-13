"""Offline checks of the conservative, app-only stdlib trim."""
import pathlib
import subprocess
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).with_name('trim_ios_python.sh')


class TrimTests(unittest.TestCase):
    def test_allowlist_and_idempotence(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            stdlib = root / 'Runner.app/python/lib/python3.14'
            for name in ('test', 'idlelib', 'turtledemo', 'ensurepip', 'encodings',
                         'lib-dynload', 'site-packages', 'urllib', 'importlib', 'sqlite3'):
                folder = stdlib / name
                folder.mkdir(parents=True)
                (folder / '__init__.py').write_text('# fixture\n')
            for name in ('ssl.py', 'hashlib.py', 'LICENSE.txt'):
                (stdlib / name).write_text('# fixture\n')
            other = root / 'Python.xcframework/lib/python3.14/test'
            other.mkdir(parents=True)
            for _ in range(2):
                subprocess.run(['bash', str(SCRIPT), str(stdlib)], check=True, capture_output=True)
            for name in ('test', 'idlelib', 'turtledemo', 'ensurepip'):
                self.assertFalse((stdlib / name).exists())
            for name in ('encodings', 'lib-dynload', 'site-packages', 'urllib', 'importlib',
                         'sqlite3', 'ssl.py', 'hashlib.py', 'LICENSE.txt'):
                self.assertTrue((stdlib / name).exists())
            self.assertTrue(other.is_dir())

    def test_invalid_paths_fail_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            (root / 'test').mkdir()
            for args in ([], [''], [str(root)], [str(root / 'python/lib/python3.14')]):
                result = subprocess.run(['bash', str(SCRIPT), *args], capture_output=True)
                self.assertNotEqual(result.returncode, 0)
            self.assertTrue((root / 'test').is_dir())


if __name__ == '__main__':
    unittest.main()
