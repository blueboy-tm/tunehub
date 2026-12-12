#!/usr/bin/env python3
"""Development-only A/B extraction benchmark. Never changes the app runtime."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import platform
import shutil
import signal
import statistics
import subprocess
import tempfile
import time
from urllib.parse import urlsplit

from prepare_runtime import digest, verified_asset, LOCK as RUNTIME_LOCK

LOCK = Path(__file__).resolve().parents[1] / 'quickjs-evaluation.lock.json'
FORMAT_FIELDS = ('format_id', 'protocol', 'ext', 'vcodec', 'acodec', 'width',
                 'height', 'fps', 'language', 'audio_channels', 'dynamic_range', 'has_drm')


def host_target():
    if platform.system() != 'Linux':
        raise ValueError('Linux evaluation only')
    target = {'x86_64': 'linux-x64', 'aarch64': 'linux-arm64'}.get(platform.machine())
    if target is None:
        raise ValueError('unsupported architecture')
    return target


def check_runtime(root, target):
    manifest = json.loads((root / 'manifest.json').read_text())
    lock = json.loads(RUNTIME_LOCK.read_text())
    if (manifest['schema'] != 1 or manifest['target'] != target
            or manifest['yt_dlp_version'] != lock['yt_dlp_version']
            or manifest['deno_version'] != lock['deno_version']
            or manifest['files']['yt-dlp'] != lock['targets'][target]['yt_dlp']['sha256']):
        raise ValueError('runtime does not match phase 2 lock')
    for name in ('yt-dlp', 'deno'):
        path = root / name
        if path.is_symlink() or not path.is_file() or not os.access(path, os.X_OK):
            raise ValueError('runtime executable missing or invalid')
        if digest(path) != manifest['files'][name]:
            raise ValueError('runtime digest mismatch')
    return manifest


def prepare_qjs(output, target, lock):
    if lock['schema'] != 1:
        raise ValueError('invalid evaluation lock')
    spec = lock['targets'][target]
    output.mkdir(parents=True, exist_ok=True, mode=0o700)
    cache = output / '_downloads'
    cache.mkdir(exist_ok=True, mode=0o700)
    url = f"https://github.com/quickjs-ng/quickjs/releases/download/v{lock['version']}/{spec['asset']}"
    asset = verified_asset(cache, url, spec['sha256'])
    dest = output / 'qjs'
    with tempfile.TemporaryDirectory(dir=output) as stage:
        staged = Path(stage) / 'qjs'
        shutil.copyfile(asset, staged)
        if digest(staged) != spec['sha256']:
            raise ValueError('QuickJS SHA-256 mismatch')
        staged.chmod(0o755)
        os.replace(staged, dest)
    return dest


def safe_url(value):
    u = urlsplit(value)
    if (u.scheme != 'https' or u.username or u.password or u.port is not None
            or u.hostname not in {'youtube.com', 'www.youtube.com', 'music.youtube.com',
                                  'youtu.be', 'soundcloud.com', 'www.soundcloud.com'}):
        raise ValueError('use an authorized public HTTPS media page on YouTube or SoundCloud')
    return value


def format_signature(info):
    # A multiset preserves duplicate format IDs (e.g. alternate audio tracks).
    # Do not include signed URLs, headers, metadata titles or cookies.
    result = Counter()
    for f in info.get('formats', []):
        url = f.get('url') or ''
        if not isinstance(url, str):
            continue
        parsed = urlsplit(url)
        if (parsed.scheme not in {'http', 'https'} or not parsed.hostname
                or parsed.username is not None or parsed.password is not None
                or f.get('protocol') == 'mhtml'
                or (f.get('vcodec') == 'none' and f.get('acodec') == 'none')):
            continue
        # Match the application's filtering, including unknown HLS audio codecs.
        key = tuple(str(f.get(k, '')) for k in FORMAT_FIELDS)
        result[key] += 1
    return result


def warning_summary(stderr):
    result = Counter()
    for line in stderr.splitlines():
        if not line.lstrip().startswith('WARNING:'):
            continue
        lower = line.lower()
        if 'ffmpeg' in lower and ('not found' in lower or 'not installed' in lower):
            result['ffmpeg_missing'] += 1
        elif 'javascript' in lower or 'challenge' in lower or '[jsc' in lower:
            result['javascript_warning'] += 1
        else:
            result['other_warning'] += 1
    return dict(result)


def child_environment(runtime, private):
    # Mirrors production's proxy/locale allowlist, with a private temporary dir
    # (QuickJS EJS uses temporary scripts) and no dependency on system PATH.
    allowed = {'HOME', 'LANG', 'LANGUAGE', 'TZ', 'http_proxy', 'https_proxy',
               'all_proxy', 'no_proxy', 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY'}
    env = {k: v for k, v in os.environ.items() if k in allowed or k.startswith('LC_')}
    env.update(PATH=str(runtime), TMPDIR=str(private), TMP=str(private), TEMP=str(private),
               DENO_DIR=str(private / 'deno-cache'))
    return env


def run_once(runtime, engine, executable, url, timeout, require_solver):
    command = [str(runtime / 'yt-dlp'), '--ignore-config', '--no-plugin-dirs',
               '--no-remote-components', '--no-update', '--no-playlist', '--playlist-end', '1',
               '--skip-download', '--dump-single-json', '--no-progress', '--socket-timeout', '15',
               '--retries', '1', '--extractor-retries', '1', '--no-cache-dir', '--verbose',
               '--no-js-runtimes', '--js-runtimes', f'{engine}:{executable}', '--', url]
    with tempfile.TemporaryDirectory(prefix='tunehub-js-eval-') as tmp:
        private = Path(tmp)
        # GNU time is optional, for development only; peak RSS is not aggregate
        # process-tree memory. The benchmark works without it.
        time_file = private / 'rss'
        # macOS ships BSD time, which does not support GNU -f/-o.
        measure = (platform.system() == 'Linux'
                   and Path('/usr/bin/time').is_file()
                   and os.access('/usr/bin/time', os.X_OK))
        if measure:
            command = ['/usr/bin/time', '-f', '%M', '-o', str(time_file), '--', *command]
        start = time.monotonic()
        with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              stdin=subprocess.DEVNULL, env=child_environment(runtime, private),
                              cwd=private, start_new_session=True) as proc:
            try:
                out, err = proc.communicate(timeout=timeout)
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                proc.communicate()
                return {'ok': False, 'error': 'timeout', 'seconds': round(time.monotonic() - start, 3)}, Counter()
        report = {'ok': False, 'seconds': round(time.monotonic() - start, 3), 'exit_code': proc.returncode}
        if measure:
            try:
                report['peak_rss_kib'] = int(time_file.read_text().strip().splitlines()[-1])
            except (OSError, ValueError, IndexError):
                pass
        stderr = err.decode('utf-8', errors='replace')
        report['warnings'] = warning_summary(stderr)
        report['solver_observed'] = f'[jsc:{engine}] Solving JS challenges' in stderr
        report['bundled_ejs_observed'] = any(f'[jsc:{engine}]' in line and 'source: python package' in line
                                             for line in stderr.splitlines())
        if proc.returncode != 0:
            report['error'] = 'engine_failed'
            return report, Counter()
        try:
            info = json.loads(out)
            signature = format_signature(info)
            if not signature or not isinstance(info.get('id'), str):
                raise ValueError('empty formats or identity')
        except (ValueError, TypeError, AttributeError):
            report['error'] = 'invalid_or_empty_json'
            return report, Counter()
        report['media_id'] = info['id']
        report['format_count'] = sum(signature.values())
        report['ok'] = not require_solver or (report['solver_observed'] and report['bundled_ejs_observed'])
        if not report['ok']:
            report['error'] = 'solver_not_confirmed'
        return report, signature


def difference(left, right):
    return [{'format': dict(zip(FORMAT_FIELDS, key)), 'count': count}
            for key, count in sorted((left - right).items())]


def compare_round(deno, quickjs):
    dr, ds = deno
    qr, qs = quickjs
    same_id = dr.get('media_id') is not None and dr.get('media_id') == qr.get('media_id')
    return {'same_media_id': same_id,
            'same_formats': bool(dr['ok'] and qr['ok'] and same_id and ds == qs),
            'only_deno': difference(ds, qs), 'only_quickjs': difference(qs, ds)}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--runtime-dir', required=True, type=Path)
    p.add_argument('--output', required=True, type=Path, help='separate build directory for qjs')
    p.add_argument('--url', required=True)
    p.add_argument('--rounds', type=int, default=3)
    p.add_argument('--timeout', type=int, default=90)
    args = p.parse_args()
    if not 1 <= args.rounds <= 5 or not 10 <= args.timeout <= 180:
        p.error('rounds 1–5, timeout 10–180 seconds')
    try:
        url = safe_url(args.url)
        target = host_target()
        runtime, output = args.runtime_dir.resolve(), args.output.resolve()
        if output == runtime or runtime in output.parents or output in runtime.parents:
            raise ValueError('evaluation output must be separate from runtime')
        manifest = check_runtime(runtime, target)
        lock = json.loads(LOCK.read_text())
        qjs = prepare_qjs(output, target, lock)
        engines = {'deno': runtime / 'deno', 'quickjs': qjs}
        require_solver = urlsplit(url).hostname not in {'soundcloud.com', 'www.soundcloud.com'}
        result = {'target': target, 'yt_dlp_version': manifest['yt_dlp_version'],
                  'deno_version': manifest['deno_version'], 'quickjs_ng_version': lock['version'],
                  'binary_bytes': {k: v.stat().st_size for k, v in engines.items()},
                  'yt_dlp_bytes': (runtime / 'yt-dlp').stat().st_size, 'rounds': []}
        all_runs = {'deno': [], 'quickjs': []}
        for index in range(args.rounds):
            order = list(engines) if index % 2 == 0 else list(reversed(engines))
            samples = {}
            for name in order:
                samples[name] = run_once(runtime, name, engines[name], url, args.timeout, require_solver)
                all_runs[name].append(samples[name])
            result['rounds'].append({'round': index + 1, 'order': order,
                                     **{k: v[0] for k, v in samples.items()},
                                     'comparison': compare_round(samples['deno'], samples['quickjs'])})
        result['summary'] = {}
        for name, runs in all_runs.items():
            successful = [(r, s) for r, s in runs if r['ok']]
            result['summary'][name] = {
                'successful_runs': len(successful),
                'median_seconds': round(statistics.median(r['seconds'] for r, _ in successful), 3) if successful else None,
                'stable_formats': len(successful) == args.rounds and all(s == successful[0][1] for _, s in successful),
            }
        result['all_rounds_match'] = all(r['comparison']['same_formats'] for r in result['rounds'])
        print(json.dumps(result, indent=2, ensure_ascii=False))
        return 0 if result['all_rounds_match'] else 1
    except (OSError, ValueError, KeyError, TypeError) as exc:
        # Never print exception values; may include paths or credentials.
        print(json.dumps({'ok': False, 'error': type(exc).__name__, 'stage': 'prepare_or_run'}))
        return 2


if __name__ == '__main__':
    raise SystemExit(main())
