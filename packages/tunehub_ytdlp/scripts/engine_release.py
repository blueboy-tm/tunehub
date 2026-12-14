#!/usr/bin/env python3
"""Prepare, sign and publish TuneHub engine releases. Build host only."""
import argparse
import base64
from datetime import date
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parents[3]
LOCK = ROOT / 'packages/tunehub_ytdlp/lib/runtime.lock.json'
UPSTREAM = 'https://github.com/yt-dlp/yt-dlp/releases/download'
FINGERPRINT = 'AC0CBBE6848D6A873464AF4E57CF65933B5A7581'
SPKI = bytes.fromhex('302a300506032b6570032100')
TARGETS = ('linux-x64', 'linux-arm64', 'windows-x64', 'windows-arm64', 'macos-universal')
ANDROID_TAG = 'engine-android-v8-standalone'
DESKTOP_TAG = 'engine-desktop-stable'
SHA = re.compile(r'[0-9a-f]{64}')
MAX_TREE = 512 * 1024 * 1024
MAX_TAR = MAX_TREE + 8 * 1024 * 1024


def require(condition, message):
    if not condition:
        raise ValueError(message)


def canonical(data):
    return (json.dumps(data, sort_keys=True, separators=(',', ':'), ensure_ascii=True) + '\n').encode()


def digest(path):
    with path.open('rb') as source:
        return hashlib.file_digest(source, 'sha256').hexdigest()


def version_tuple(version):
    require(isinstance(version, str) and re.fullmatch(r'\d{4}\.\d{2}\.\d{2}(?:\.\d{1,4})?', version), 'invalid stable yt-dlp version')
    parts = [int(part) for part in version.split('.')]
    date(*parts[:3])
    return (*parts[:3], parts[3] if len(parts) == 4 else 0)


def sequence(version):
    y, m, d, patch = version_tuple(version)
    return (y * 10000 + m * 100 + d) * 10000 + patch


def read_json(path, limit=1024 * 1024):
    require(path.is_file() and not path.is_symlink() and path.stat().st_size <= limit, 'invalid JSON file')
    return json.loads(path.read_bytes())


def gh_api(path):
    # Used only against GitHub's API, never for CDN downloads.
    headers = {'User-Agent': 'TuneHub-engine-release', 'Accept': 'application/vnd.github+json'}
    token = os.environ.get('GH_TOKEN') or os.environ.get('GITHUB_TOKEN')
    if token and path.startswith('repos/blueboy-tm/tunehub/'):
        headers['Authorization'] = 'Bearer ' + token
    request = urllib.request.Request('https://api.github.com/' + path, headers=headers)
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            return None
    with urllib.request.build_opener(NoRedirect()).open(request, timeout=30) as response:
        require(response.geturl().startswith('https://api.github.com/'), 'unexpected API redirect')
        raw = response.read(2 * 1024 * 1024 + 1)
    require(len(raw) <= 2 * 1024 * 1024, 'oversized release metadata')
    return json.loads(raw)


def checksum_map(raw):
    result = {}
    for line in raw.splitlines():
        match = re.fullmatch(r'([a-f0-9]{64}) [ *]([^\r\n]+)', line)
        require(match is not None, 'invalid upstream checksum list')
        sha, name = match.groups()
        require(name not in result, 'duplicate upstream asset')
        result[name] = sha
    return result


def upstream_checksums(version, work):
    from prepare_runtime import download
    for name in ('SHA2-256SUMS', 'SHA2-256SUMS.sig'):
        download(f'{UPSTREAM}/{version}/{name}', work / name)
    download(f'https://raw.githubusercontent.com/yt-dlp/yt-dlp/{version}/public.key', work / 'public.key')
    home = work / 'gpg'
    home.mkdir(mode=0o700)
    gpg = ['gpg', '--batch', '--no-options', '--homedir', str(home)]
    subprocess.run([*gpg, '--import', str(work / 'public.key')], check=True, capture_output=True, timeout=30)
    keys = subprocess.check_output([*gpg, '--with-colons', '--fingerprint', '--list-keys'], text=True, timeout=30)
    primary = []
    pending = False
    for line in keys.splitlines():
        fields = line.split(':')
        if fields[0] == 'pub':
            pending = True
        elif fields[0] == 'fpr' and pending:
            primary.append(fields[9])
            pending = False
    require(primary == [FINGERPRINT], 'upstream primary key differs from reviewed fingerprint')
    verified = subprocess.check_output([*gpg, '--status-fd', '1', '--verify', str(work / 'SHA2-256SUMS.sig'), str(work / 'SHA2-256SUMS')], text=True, stderr=subprocess.DEVNULL, timeout=30)
    valid = [line.split() for line in verified.splitlines() if line.startswith('[GNUPG:] VALIDSIG ')]
    bad_status = {'BADSIG', 'ERRSIG', 'EXPSIG', 'EXPKEYSIG', 'REVKEYSIG',
                  'KEYEXPIRED', 'SIGEXPIRED', 'KEYREVOKED', 'NO_PUBKEY'}
    require(not any(line.split()[1] in bad_status for line in verified.splitlines()
                    if line.startswith('[GNUPG:] ') and len(line.split()) > 1), 'upstream signature or key is invalid')
    require(len(valid) == 1 and (valid[0][2] == FINGERPRINT or valid[0][-1] == FINGERPRINT),
            'upstream signature is not from pinned key')
    return checksum_map((work / 'SHA2-256SUMS').read_text())


def portable(name):
    require(name.isascii() and 0 < len(name) <= 256, 'non-portable runtime path')
    for part in name.split('/'):
        require(part not in ('', '.', '..') and not part.endswith((' ', '.')) and not re.search(r'[<>:"\\|?*\x00-\x1f]', part), 'unsafe runtime path')
        require(not re.fullmatch(r'CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|COM[1-9]|LPT[1-9]', part.split('.')[0], re.I), 'reserved runtime path')


def manifest_paths(manifest, target):
    require(manifest['target'] == target and manifest['schema'] == (1 if target.startswith('linux-') else 2), 'wrong runtime layout')
    files = manifest['files']
    require(isinstance(files, dict) and 0 < len(files) <= 4098 and 'manifest.json' not in files, 'invalid runtime inventory')
    seen = {'manifest.json': ('manifest.json', True)}
    for name, sha in files.items():
        portable(name)
        require(isinstance(sha, str) and SHA.fullmatch(sha), 'invalid runtime digest')
        parts = name.split('/')
        for i in range(1, len(parts)+1):
            path = '/'.join(parts[:i])
            item = (path, i == len(parts))
            existing = seen.get(path.lower())
            require(existing is None or (existing == item and not item[1]), 'colliding runtime paths')
            seen[path.lower()] = item
    return files


def pack_desktop(tree, archive, target):
    manifest = read_json(tree / 'manifest.json')
    files = manifest_paths(manifest, target)
    actual = set()
    for path in tree.rglob('*'):
        require(not path.is_symlink() and not getattr(path, 'is_junction', lambda: False)(), 'runtime link')
        if path.is_file():
            actual.add(path.relative_to(tree).as_posix())
        else:
            require(path.is_dir(), 'unexpected runtime object')
    require(actual == {*files, 'manifest.json'}, 'runtime inventory differs')
    require(sum((tree / name).stat().st_size for name in files) <= MAX_TREE, 'runtime too large')
    with tarfile.open(archive, 'x', format=tarfile.USTAR_FORMAT) as tar:
        for name in ['manifest.json', *sorted(files)]:
            path = tree / name
            if name in files:
                require(digest(path) == files[name], 'runtime file digest differs')
            info = tarfile.TarInfo(name)
            info.size = path.stat().st_size
            info.mode = 0o644
            with path.open('rb') as source:
                tar.addfile(info, source)
    return desktop_template(archive, target)


def desktop_template(archive, target):
    size = archive.stat().st_size
    require(2048 <= size <= MAX_TAR and size % 512 == 0, 'invalid desktop archive size')
    with tarfile.open(archive, 'r:') as tar:
        first = tar.next()
        require(first is not None and first.name == 'manifest.json' and first.isfile() and first.size <= 1024*1024, 'missing first manifest')
        raw = tar.extractfile(first).read()
        manifest = json.loads(raw)
        remaining = dict(manifest_paths(manifest, target))
        total = 0
        for item in iter(tar.next, None):
            total += item.size
            require(item.isfile() and item.type in (tarfile.REGTYPE, tarfile.AREGTYPE) and item.name in remaining and total <= MAX_TREE, 'invalid archive member')
            with tar.extractfile(item) as source:
                h = hashlib.file_digest(source, 'sha256').hexdigest()
            require(h == remaining.pop(item.name), 'archive member digest differs')
        require(not remaining, 'missing archive members')
    return {'schema': 2, 'kind': 'tunehub.desktop-runtime-approval', 'channel': 'desktop-stable',
            'target': target, 'manifest_schema': manifest['schema'], 'runtime_protocol': 'desktop-cli-v1',
            'sequence': sequence(manifest['yt_dlp_version']), 'yt_dlp_version': manifest['yt_dlp_version'],
            'ejs_version': manifest['ejs_version'], 'deno_version': manifest['deno_version'],
            'manifest_sha256': hashlib.sha256(raw).hexdigest(), 'archive_bytes': size, 'archive_sha256': digest(archive)}


def candidate(output, requested=None):
    from prepare_runtime import prepare, verified_asset
    import modular_engine
    baseline = read_json(LOCK)
    release = gh_api('repos/yt-dlp/yt-dlp/releases/latest')
    version = release['tag_name']
    require(not release['draft'] and not release['prerelease'], 'not a stable upstream release')
    if requested:
        require(requested == version, 'requested version is no longer latest stable')
    if version_tuple(version) <= version_tuple(baseline['yt_dlp_version']):
        print('No stable successor to bundled engine')
        return
    # The signed previous sequence is checked again at publication. Feed titles
    # are only an optimization to avoid rebuilding an already published version.
    import urllib.error
    current = []
    for tag in (ANDROID_TAG, DESKTOP_TAG):
        try:
            feed = gh_api(f'repos/blueboy-tm/tunehub/releases/tags/{tag}')
            current.append(not feed['draft'] and feed['name'] == f'TuneHub engine {version} ({tag})')
        except urllib.error.HTTPError as error:
            if error.code != 404:
                raise
            current.append(False)
    if all(current) and not requested:
        print('Both feeds already report this stable version')
        return
    require(not output.exists(), 'candidate output already exists')
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='engine-candidate-', dir=output.parent) as temp:
        work = Path(temp)
        sums = upstream_checksums(version, work)
        lock = json.loads(json.dumps(baseline))
        lock['yt_dlp_version'] = version
        lock['mobile']['yt_dlp_source_sha256'] = sums['yt-dlp.tar.gz']
        for spec in lock['targets'].values():
            spec['yt_dlp']['sha256'] = sums[spec['yt_dlp']['asset']]
        cache = work / 'sources'
        cache.mkdir()
        ejs = lock['ejs_version']
        wheel = f'yt_dlp_ejs-{ejs}-py3-none-any.whl'
        source = verified_asset(cache, f'{UPSTREAM}/{version}/yt-dlp.tar.gz', sums['yt-dlp.tar.gz'])
        shutil.copyfile(source, cache / f'yt-dlp-{version}.tar.gz')
        source = verified_asset(cache, f'https://github.com/yt-dlp/ejs/releases/download/{ejs}/{wheel}', lock['mobile']['ejs_wheel_sha256'])
        shutil.copyfile(source, cache / wheel)
        stage = work / 'candidate'
        stage.mkdir()
        (stage / 'desktop').mkdir()
        (stage / 'reviewed-lock.json').write_bytes(canonical(lock))
        # Existing builder validates the pinned EJS series, vendor hashes and hook.
        modular_engine.build(cache, stage / 'android', lock, sequence(version))
        modular_engine.build(cache, work / 'repro', lock, sequence(version))
        for name in ('engine.zip', 'engine-manifest.json'):
            require(digest(stage / 'android' / name) == digest(work / 'repro' / name), 'Android package is not reproducible')
        for target in TARGETS:
            tree = work / 'runtimes' / target
            prepare(target, tree, lock)
            archive = stage / 'desktop' / f'runtime-{target}.tar'
            template = pack_desktop(tree, archive, target)
            (stage / 'desktop' / f'runtime-{target}.json').write_bytes(canonical(template))
            shutil.rmtree(tree)
        files = {p.relative_to(stage).as_posix(): digest(p) for p in sorted(stage.rglob('*')) if p.is_file()}
        index = {'schema': 1, 'version': version, 'sequence': sequence(version), 'files': files,
                 'native_validation': 'NOT RUN - build-host checks only'}
        (stage / 'index.json').write_bytes(canonical(index))
        stage.rename(output)
    print('Candidate index SHA-256:', digest(output / 'index.json'))


def expected_files(signed=False):
    names = {'reviewed-lock.json', 'android/engine.zip', 'android/engine-manifest.json'}
    for target in TARGETS:
        names.update(f'desktop/runtime-{target}.{ext}' for ext in ('tar', 'json'))
    if signed:
        names.add('android/engine-manifest.sig')
        names.update(f'desktop/runtime-{target}.sig' for target in TARGETS)
    return names


def verify_index(root, expected, signed=False):
    require(SHA.fullmatch(expected) and digest(root / 'index.json') == expected, 'reviewed candidate digest differs')
    index = read_json(root / 'index.json')
    require(index['schema'] == 1 and index['sequence'] == sequence(index['version']) and set(index['files']) == expected_files(signed), 'invalid candidate index')
    actual = set()
    for path in root.rglob('*'):
        require(not path.is_symlink(), 'candidate contains links')
        if path.is_file():
            actual.add(path.relative_to(root).as_posix())
        else:
            require(path.is_dir(), 'unexpected candidate file type')
    require(actual == {*index['files'], 'index.json'}, 'unexpected candidate inventory')
    for name, sha in index['files'].items():
        require(SHA.fullmatch(sha) and digest(root / name) == sha, 'candidate file digest differs')
    return index


def openssl_public(key):
    der = subprocess.check_output(['openssl', 'pkey', '-in', str(key), '-pubout', '-outform', 'DER'], timeout=15)
    require(der.startswith(SPKI) and len(der) == len(SPKI) + 32, 'not an Ed25519 signing key')
    return der


def sign_file(key, source, signature):
    subprocess.run(['openssl', 'pkeyutl', '-sign', '-rawin', '-inkey', str(key), '-in', str(source), '-out', str(signature)], check=True, timeout=15)


def verify_file(public_der, source, signature):
    require(signature.stat().st_size == 64, 'invalid signature length')
    with tempfile.TemporaryDirectory() as work:
        pub = Path(work) / 'public.der'
        pub.write_bytes(public_der)
        subprocess.run(['openssl', 'pkeyutl', '-verify', '-rawin', '-pubin', '-keyform', 'DER', '-inkey', str(pub), '-in', str(source), '-sigfile', str(signature)], check=True, capture_output=True, timeout=15)


def public_keys():
    desktop = base64.b64decode(os.environ['TUNEHUB_DESKTOP_PUBLIC_KEY'], validate=True)
    android = base64.b64decode(os.environ['TUNEHUB_ANDROID_PUBLIC_KEY'], validate=True)
    require(len(desktop) == 32 and len(android) == len(SPKI)+32 and android.startswith(SPKI) and android != SPKI+desktop, 'invalid or reused channel trust anchors')
    return SPKI+desktop, android


def sign_candidate(root, expected, output, desktop_key, android_key):
    import modular_engine
    index = verify_index(root, expected)
    desktop_pub, android_pub = public_keys()
    require(openssl_public(desktop_key) == desktop_pub and openssl_public(android_key) == android_pub, 'private key does not match configured app trust anchor')
    baseline = read_json(LOCK)
    lock = read_json(root / 'reviewed-lock.json')
    require(lock['yt_dlp_version'] == index['version'] and lock['ejs_version'] == baseline['ejs_version'] and lock['deno_version'] == baseline['deno_version'] and modular_engine._installed_runtime(lock) == modular_engine._installed_runtime(baseline), 'candidate changed compatibility tuple')
    require(not output.exists(), 'signed output already exists')
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='sign-engine-', dir=output.parent) as work:
        stage = Path(work) / 'signed'
        shutil.copytree(root, stage)
        android = stage / 'android'
        manifest = android / 'engine-manifest.json'
        android_data = read_json(manifest)
        require(android_data['sequence'] == index['sequence'] and android_data['components']['yt_dlp'] == index['version'], 'Android version or sequence differs')
        sign_file(android_key, manifest, android / 'engine-manifest.sig')
        pem = Path(work) / 'android-public.pem'
        pem.write_bytes(subprocess.check_output(['openssl', 'pkey', '-in', str(android_key), '-pubout'], timeout=15))
        modular_engine.verify(android, android / 'engine-manifest.sig', pem, baseline)
        for target in TARGETS:
            prefix = stage / 'desktop' / f'runtime-{target}'
            meta, archive, sig = (prefix.with_suffix(ext) for ext in ('.json', '.tar', '.sig'))
            template = desktop_template(archive, target)
            require(template == read_json(meta) and template['sequence'] == index['sequence'] and template['ejs_version'] == lock['ejs_version'] and template['deno_version'] == lock['deno_version'], 'desktop candidate metadata differs')
            template['key_id'] = hashlib.sha256(desktop_pub[len(SPKI):]).hexdigest()
            meta.write_bytes(canonical(template))
            sign_file(desktop_key, meta, sig)
            verify_file(desktop_pub, meta, sig)
        index['candidate_index_sha256'] = expected
        index['files'] = {name: digest(stage / name) for name in sorted(expected_files(True))}
        (stage / 'index.json').write_bytes(canonical(index))
        stage.rename(output)
    print('Signed index SHA-256:', digest(output / 'index.json'))


def gh(*args, **kwargs):
    return subprocess.run(['gh', *map(str, args)], check=True, text=True, timeout=600, **kwargs)


def previous_release(tag, repo, root, public, new_sequence):
    # Only 404 means absent; all other API failures stop publication.
    import urllib.error
    try:
        info = gh_api(f'repos/{repo}/releases/tags/{tag}')
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return False
        raise
    require(not info['draft'] and not info.get('immutable', False), 'existing feed is draft or immutable; owner must resolve')
    root.mkdir()
    names = (['engine-manifest.json'] if tag == ANDROID_TAG else [f'runtime-{target}.json' for target in TARGETS])
    expected = set()
    for name in names:
        sig = str(Path(name).with_suffix('.sig'))
        payload = 'engine.zip' if tag == ANDROID_TAG else str(Path(name).with_suffix('.tar'))
        expected.update((name, sig, payload))
        gh('release', 'download', tag, '--repo', repo, '--dir', root, '--pattern', name, '--pattern', sig)
        verify_file(public, root / name, root / sig)
        data = read_json(root / name)
        require(type(data['sequence']) is int and 0 < data['sequence'] < new_sequence, 'feed sequence must increase')
    require({asset['name'] for asset in info['assets']} == expected, 'unexpected existing feed assets; owner must resolve')
    return True


def publish(root, expected, repo, revision):
    require(repo == 'blueboy-tm/tunehub' and re.fullmatch(r'[a-f0-9]{40}', revision), 'unexpected release repository or revision')
    index = verify_index(root, expected, signed=True)
    desktop_pub, android_pub = public_keys()
    android = root / 'android'
    verify_file(android_pub, android / 'engine-manifest.json', android / 'engine-manifest.sig')
    android_data = read_json(android / 'engine-manifest.json')
    require(android_data['sequence'] == index['sequence'] and android_data['payload']['sha256'] == digest(android / 'engine.zip'), 'signed Android bytes differ')
    for target in TARGETS:
        prefix = root / 'desktop' / f'runtime-{target}'
        meta, archive, sig = (prefix.with_suffix(ext) for ext in ('.json', '.tar', '.sig'))
        verify_file(desktop_pub, meta, sig)
        template = desktop_template(archive, target)
        template['key_id'] = hashlib.sha256(desktop_pub[len(SPKI):]).hexdigest()
        require(read_json(meta) == template and template['sequence'] == index['sequence'], 'signed desktop bytes differ')
    with tempfile.TemporaryDirectory() as temp:
        channels = [(ANDROID_TAG, android, android_pub), (DESKTOP_TAG, root / 'desktop', desktop_pub)]
        # Preflight both feeds before any mutation.
        existing = {tag: previous_release(tag, repo, Path(temp)/tag, pub, index['sequence']) for tag, _, pub in channels}
        for tag, directory, _ in channels:
            title = f'TuneHub engine {index["version"]} ({tag})'
            if not existing[tag]:
                gh('release', 'create', tag, '--repo', repo, '--target', revision, '--draft', '--title', title, '--notes', f'Signed engine sequence {index["sequence"]}')
            # Fixed-name feeds cannot be atomically replaced. Publish payloads,
            # then signatures, then approvals; clients reject mismatched bytes.
            for patterns in (('*.zip', '*.tar'), ('*.sig',), ('*.json',)):
                paths = sorted(path for pattern in patterns for path in directory.glob(pattern))
                if paths:
                    gh('release', 'upload', tag, *paths, '--repo', repo, '--clobber')
            gh('release', 'edit', tag, '--repo', repo, '--draft=false', '--latest=false', '--title', title, '--notes', f'Signed engine sequence {index["sequence"]}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subs = parser.add_subparsers(dest='action', required=True)
    build = subs.add_parser('candidate')
    build.add_argument('--output', type=Path, required=True)
    build.add_argument('--version')
    sign = subs.add_parser('sign')
    sign.add_argument('--candidate', type=Path, required=True)
    sign.add_argument('--digest', required=True)
    sign.add_argument('--output', type=Path, required=True)
    sign.add_argument('--desktop-key', type=Path, required=True)
    sign.add_argument('--android-key', type=Path, required=True)
    pub = subs.add_parser('publish')
    pub.add_argument('--signed', type=Path, required=True)
    pub.add_argument('--digest', required=True)
    pub.add_argument('--repo', required=True)
    pub.add_argument('--revision', required=True)
    args = parser.parse_args()
    if args.action == 'candidate':
        candidate(args.output, args.version)
    elif args.action == 'sign':
        sign_candidate(args.candidate, args.digest, args.output, args.desktop_key, args.android_key)
    else:
        publish(args.signed, args.digest, args.repo, args.revision)


if __name__ == '__main__':
    main()
