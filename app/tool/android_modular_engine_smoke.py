"""Offline native modular-engine lifecycle against an isolated Android test APK."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import time
import uuid
import zipfile

PACKAGE = 'dev.tunehub.app.enginetest'
COMPONENT = PACKAGE + '/dev.tunehub.app.MainActivity'
INBOX = '/sdcard/Android/data/' + PACKAGE + '/files/engine-test'
FILES = ('engine-manifest.json', 'engine-manifest.sig', 'engine.zip')
BASELINE = '2026.12.06'
SUCCESSOR = '2026.12.12'


def sha(data):
    return hashlib.sha256(data).hexdigest()


def prepare(root, key):
    original = root / 'fixture-2'
    raw = json.loads((original / FILES[0]).read_bytes())
    with zipfile.ZipFile(original / FILES[2]) as zipped:
        source = {name: zipped.read(name) for name in zipped.namelist()}
    for label, update, append, extra, mode in (
        ('incompatible', {'runtime': {**raw['runtime'], 'python': '3.15.0'}}, None, None, None),
        ('obsolete', {'sequence': 0}, None, None, None),
        ('zip', {}, None, ('../../outside.py', b'fixture'), None),
        ('shadow', {}, None, ('sitecustomize.py', b'fixture'), None),
        ('symlink', {}, None, ('yt_dlp/unsafe.py', b'/tmp/outside'), 0o120777),
        ('native', {}, None, ('yt_dlp/unsafe.so', b'fixture'), None),
        ('ejs', {}, None, ('yt_dlp_ejs/yt/solver/core.min.js', b'// invalid solver fixture'), None),
        ('failed-import', {'sequence': 3}, b"\nraise ImportError('activation failure fixture')\n", None, None),
        ('crash', {'sequence': 4}, b'\nimport os\nos._exit(77)  # test-only process interruption\n', None, None),
    ):
        candidate = root / label
        candidate.mkdir(exist_ok=True)
        manifest = {**raw, **update}
        if append or extra:
            files = source.copy()
            if append:
                files['yt_dlp/__init__.py'] += append
            if extra:
                files[extra[0]] = extra[1]
            with zipfile.ZipFile(candidate / FILES[2], 'w') as zipped:
                for name, content in sorted(files.items()):
                    item = zipfile.ZipInfo(name, (1980, 1, 1, 0, 0, 0))
                    item.create_system = 3
                    item.external_attr = (mode if extra and name == extra[0] and mode else 0o100644) << 16
                    zipped.writestr(item, content, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
            archive = (candidate / FILES[2]).read_bytes()
            manifest['payload'] = {**raw['payload'], 'bytes': len(archive), 'sha256': sha(archive)}
        else:
            shutil.copyfile(original / FILES[2], candidate / FILES[2])
        (candidate / FILES[0]).write_text(json.dumps(manifest, sort_keys=True, separators=(',', ':')) + '\n')
        sign(candidate, key)
    for label in ('corrupt', 'truncated', 'tampered', 'signature', 'wrong-key'):
        candidate = root / label
        candidate.mkdir(exist_ok=True)
        for file in FILES:
            shutil.copyfile(original / file, candidate / file)
        if label in ('corrupt', 'truncated'):
            archive = (candidate / FILES[2]).read_bytes()
            (candidate / FILES[2]).write_bytes(
                archive[:100] if label == 'truncated' else archive[:-1] + bytes([archive[-1] ^ 1]),
            )
        if label == 'tampered':
            manifest = (candidate / FILES[0]).read_bytes()
            (candidate / FILES[0]).write_bytes(manifest.replace(b'"sequence":2', b'"sequence":9'))
        if label == 'signature':
            (candidate / FILES[1]).write_bytes(bytes(64))
        if label == 'wrong-key':
            untrusted = root / 'untrusted-test.pem'
            subprocess.run(['openssl', 'genpkey', '-algorithm', 'Ed25519', '-out', str(untrusted)], check=True)
            try:
                sign(candidate, untrusted)
            finally:
                untrusted.unlink()


def sign(package, key):
    subprocess.run([
        'openssl', 'pkeyutl', '-sign', '-rawin', '-inkey', str(key),
        '-in', str(package / FILES[0]), '-out', str(package / FILES[1]),
    ], check=True)


class Device:
    def __init__(self, serial, *, allow_physical_device=False):
        if not serial.startswith('emulator-') and not allow_physical_device:
            raise ValueError('Use an emulator or explicitly pass --allow-physical-device')
        self.serial = serial

    def adb(self, *args, check=True):
        command = subprocess.run(['adb', '-s', self.serial, *map(str, args)],
                                 text=True, capture_output=True, timeout=90, check=check)
        return command.stdout.strip()

    def start(self, action):
        self.adb('shell', 'am', 'start', '-n', COMPONENT, '--es', 'tunehubEngineFixture', action)

    def logs(self):
        return self.adb('logcat', '-d', '-v', 'raw', '-s', 'TuneHubEngineFixture:I').splitlines()

    def log_marker(self):
        marker = f'fixture-marker-{uuid.uuid4().hex}'
        self.adb('shell', 'log', '-t', 'TuneHubEngineFixture', marker)
        return marker

    def logs_after(self, marker):
        lines = self.logs()
        if marker not in lines:
            raise RuntimeError('Fixture log marker no longer available')
        return lines[lines.index(marker) + 1:]

    def command(self, action, timeout=30):
        marker = self.log_marker()
        self.start(action)
        expiry = time.monotonic() + timeout
        prefix = action + ' '
        while time.monotonic() < expiry:
            new = self.logs_after(marker)
            for line in new:
                if line.startswith(prefix):
                    value = line[len(prefix):]
                    output = json.loads(value) if value.startswith('{') else value
                    if action == 'probe' and isinstance(output, dict):
                        output['origins'] = next(json.loads(info) for info in new if info.startswith('{'))
                    return output
            time.sleep(0.3)
        raise RuntimeError(f'No {action} response: {self.logs_after(marker)}')

    def push(self, directory):
        for file in FILES:
            self.adb('push', directory / file, INBOX + '/')

    def pid(self):
        return self.adb('shell', 'pidof', PACKAGE, check=False)

    def worker_pid(self):
        return self.adb('shell', 'pidof', PACKAGE + ':extraction', check=False)

    def restart(self):
        previous = self.pid()
        self.adb('shell', 'am', 'force-stop', PACKAGE)
        result = self.command('probe')
        assert self.pid() and self.pid() != previous
        return result


def expect_engine(status, version, origin):
    expected = {'ytDlp': version, 'ejs': '0.9.0', 'ytDlpOrigin': origin,
                'ejsOrigin': origin, 'v8Ejs': True}
    assert isinstance(status, dict) and status.get('origins') == expected, status
    assert status['activeYtDlp'] == version and status['activeEjs'] == '0.9.0', status


def exercise(device, root, apk, *, fresh_install=False):
    if fresh_install and device.adb('shell', 'pm', 'path', PACKAGE, check=False):
        assert device.adb('uninstall', PACKAGE) == 'Success'
    device.adb('install', '-r', apk)
    if not fresh_install:
        assert device.adb('shell', 'pm', 'clear', PACKAGE) == 'Success'
    device.adb('shell', 'mkdir', '-p', INBOX)
    expect_engine(device.command('probe'), BASELINE, 'bundled')
    print('PASS bundled CPython and offline EJS/V8 probe', flush=True)
    before = device.command('probe')
    assert str(before['mainPid']) == device.pid()
    assert str(before['workerPid']) == device.worker_pid()
    assert before['mainPid'] != before['workerPid']
    assert device.command('terminate') == 'engine_failed'
    assert device.pid() == str(before['mainPid'])
    after = device.command('probe')
    expect_engine(after, BASELINE, 'bundled')
    assert after['mainPid'] == before['mainPid'] and after['workerPid'] != before['workerPid']
    print('PASS private process death and recovery without UI restart', flush=True)
    started = time.monotonic()
    assert device.command('deadline', timeout=70) == 'engine_failed'
    assert 45 <= time.monotonic() - started < 65
    assert device.pid() == str(after['mainPid'])
    deadline_recovered = device.command('probe')
    expect_engine(deadline_recovered, BASELINE, 'bundled')
    assert deadline_recovered['mainPid'] == after['mainPid']
    assert deadline_recovered['workerPid'] != after['workerPid']
    print('PASS native watchdog retires a stuck worker; UI remains alive', flush=True)
    for fixture, error in (
        ('wrong-key', 'signature_invalid'), ('signature', 'signature_invalid'),
        ('tampered', 'signature_invalid'), ('corrupt', 'checksum_invalid'),
        ('truncated', 'checksum_invalid'), ('incompatible', 'runtime_incompatible'),
        ('ejs', 'components_incompatible'), ('zip', 'archive_invalid'),
        ('shadow', 'archive_invalid'), ('symlink', 'archive_invalid'),
        ('native', 'archive_invalid'), ('obsolete', 'release_revoked'),
    ):
        device.push(root / fixture)
        assert (actual := device.command('stage')) == error, (fixture, error, actual)
        assert device.command('status')['staging'] == 0
        print(f'PASS {fixture}: {error}', flush=True)
    device.push(root / 'fixture-1')
    assert device.command('interrupt') == 'cancelled'
    assert device.command('status')['staging'] == 0
    assert device.command('abandon')['staging'] == 1
    assert device.restart()['staging'] == 0
    print('PASS interrupted download and abandoned staging cleanup', flush=True)

    exercise_reload(device, root)


def exercise_reload(device, root):
    device.push(root / 'fixture-1')
    assert device.command('stage')['state'] == 'pending_restart'
    expect_engine(device.command('probe'), BASELINE, 'bundled')
    expect_engine(device.restart(), BASELINE, 'modular')
    # Start a fixed native operation before staging a newer signed engine.
    # The automatic reload must drain it, keep the UI PID and use a new worker.
    old = device.command('probe')
    device.push(root / 'fixture-2')
    marker = device.log_marker()
    device.start('hold')
    until = time.monotonic() + 10
    while not any(line.startswith('HOLD_STARTED pid=') for line in device.logs_after(marker)):
        if time.monotonic() >= until:
            raise RuntimeError('Native hold did not start')
        time.sleep(0.1)
    switched = device.command('stageReload', timeout=150)
    assert isinstance(switched, dict) and switched['state'] == 'active' and not switched['restartRequired'], switched
    assert switched['mainPid'] == old['mainPid'] and switched['workerPid'] != old['workerPid'], switched
    assert any(line.startswith('hold {') for line in device.logs_after(marker)), 'Native call was interrupted'
    activated = device.command('probe')
    expect_engine(activated, SUCCESSOR, 'modular')
    assert activated['previous'] == BASELINE and activated['packages'] == 2
    print('PASS automatic reload drained native work, switched signed versions and kept UI alive', flush=True)

    device.push(root / 'fixture-1')
    assert device.command('stage') == 'release_obsolete'
    rolled = device.command('rollbackReload', timeout=150)
    assert rolled['mainPid'] == activated['mainPid'] and rolled['workerPid'] != activated['workerPid']
    assert not rolled['restartRequired']
    expect_engine(device.command('probe'), BASELINE, 'modular')
    print('PASS anti-replay and rollback to previous verified engine', flush=True)

    device.push(root / 'failed-import')
    failed = device.command('stageReload', timeout=150)
    assert failed['failure'] == 'engine_initialization_failed' and not failed['restartRequired'], failed
    assert failed['mainPid'] == activated['mainPid']
    expect_engine(device.command('probe'), BASELINE, 'modular')
    print('PASS failed candidate import automatically reloads a verified fallback', flush=True)

    device.push(root / 'crash')
    assert device.command('stage')['state'] == 'pending_restart'
    device.adb('shell', 'am', 'force-stop', PACKAGE)
    first = device.command('probe')
    ui_pid = device.pid()
    assert ui_pid
    # A worker may die before its first Binder connection. In that case
    # the unsent probe can reach the recovered worker directly; sent calls
    # must never be replayed by the client.
    if isinstance(first, dict):
        recovered = first
    else:
        assert first == 'engine_failed', first
        recovered = device.command('probe')
    assert device.pid() == ui_pid == str(recovered['mainPid'])
    assert str(recovered['workerPid']) != ui_pid
    expect_engine(recovered, BASELINE, 'modular')
    assert recovered['failure'] == 'activation_interrupted' and recovered['staging'] == 0
    print('PASS incomplete activation journal detected after process termination', flush=True)

    restored = device.command('restoreReload', timeout=150)
    assert restored['mainPid'] == recovered['mainPid'] and not restored['restartRequired']
    bundled = device.command('probe')
    expect_engine(bundled, BASELINE, 'bundled')
    assert bundled['packages'] <= 1 and bundled['staging'] == 0
    print('PASS restore bundled engine and bounded cleanup without reinstalling the APK', flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--allow-physical-device', action='store_true',
                        help=f'Allow testing on a physical device and clearing only {PACKAGE}')
    parser.add_argument('--fresh-install', action='store_true',
                        help=f'Reinstall only {PACKAGE} instead of using pm clear')
    parser.add_argument('--apk', type=Path, required=True)
    parser.add_argument('--fixtures', type=Path, required=True)
    parser.add_argument('--fixture-signing-key', type=Path, required=True)
    args = parser.parse_args()
    prepare(args.fixtures, args.fixture_signing_key)
    exercise(Device(args.device, allow_physical_device=args.allow_physical_device),
             args.fixtures, args.apk, fresh_install=args.fresh_install)


if __name__ == '__main__':
    main()
