"""Pinned metadata-only adapter for the iOS native worker; no CLI or runtime downloads."""
import json
from contextlib import contextmanager
import os
import sys
from urllib.parse import urlsplit

if sys.platform == 'ios':
    with open(os.path.join(os.path.dirname(__file__), 'tunehub_runtime.lock.json'),
              encoding='utf-8') as lock:
        _pins = json.load(lock)
    _engine_versions = (_pins['yt_dlp_version'], _pins['ejs_version'],
                        _pins['mobile']['ios_jsc_adapter_version'])
    _python_version = _pins['mobile']['python_version']
else:
    VERSION = '2026.12.06'
    EJS_VERSION = '0.9.0'
    JSC_ADAPTER_VERSION = '1.0.0'
    _engine_versions = (VERSION, EJS_VERSION, JSC_ADAPTER_VERSION)
MAX_OUTPUT = 16 * 1024 * 1024
SC_HOSTS = {'soundcloud.com', 'www.soundcloud.com', 'm.soundcloud.com', 'on.soundcloud.com'}
YT_HOSTS = {'music.youtube.com', 'youtube.com', 'www.youtube.com', 'm.youtube.com', 'youtu.be'}

# Same narrow stdout contract as the evaluated EJS smoke transport.
_PREFIX = '''
var __tunehub_output = [];
var console = {
    log: (...args) => { __tunehub_output.push(args.map(String).join(' ')); },
    warn: () => {}, error: () => {}, debug: () => {}, info: () => {}
};
'''
_SUFFIX = '''
if (__tunehub_output.length !== 1) throw new Error('Expected one EJS result');
__tunehub_output[0];
'''


def evaluate_output(native, source):
    return native.eval(_PREFIX + '\n' + source + '\n' + _SUFFIX, 30000)


def ios_engine_versions():
    """Read the running components without contacting a media provider."""
    import _tunehub_jsc as native
    import yt_dlp_ejs
    from yt_dlp.version import __version__

    python = '.'.join(map(str, sys.version_info[:3]))
    versions = (__version__, yt_dlp_ejs.version, native.version())
    if versions != _engine_versions or python != _python_version:
        return {'ok': False, 'error': 'version_mismatch'}
    if native.transport() != 'webkit_worker' or native.eval('String(6 * 7)', 10000) != '42':
        return {'ok': False, 'error': 'runtime_probe_failed'}
    yt_dlp, ejs, jsc_adapter = versions
    return {'ok': True, 'ytDlp': yt_dlp, 'ejs': ejs,
            'jscAdapter': jsc_adapter, 'python': python}


@contextmanager
def runtime_hooks(native, runner):
    """Register a real JavaScriptCore provider for one serial request, not a fake CLI runtime."""
    from yt_dlp.globals import supported_js_runtimes
    from yt_dlp.utils._jsruntime import JsRuntime, JsRuntimeInfo
    from yt_dlp.extractor.youtube.jsc._builtin.ejs import EJSBaseJCP
    from yt_dlp.extractor.youtube.jsc._registry import _jsc_providers
    from yt_dlp.extractor.youtube.jsc.provider import register_provider
    from yt_dlp.extractor.youtube.pot._provider import BuiltinIEContentProvider

    class EmbeddedJSCRuntime(JsRuntime):
        def _info(self):
            version = native.version()
            return JsRuntimeInfo('jsc', '<system-jsc>', version,
                                 tuple(map(int, version.split('.'))))

    class TuneHubJSCJCP(EJSBaseJCP, BuiltinIEContentProvider):
        PROVIDER_NAME = 'jsc'
        JS_RUNTIME_NAME = 'jsc'

        def _run_js_runtime(self, stdin, /):
            return runner(self, stdin)

    registry = supported_js_runtimes.value
    providers = _jsc_providers.value
    key = TuneHubJSCJCP.PROVIDER_KEY
    if 'jsc' in registry or key in providers:
        raise ValueError('embedded provider collision')
    registry['jsc'] = EmbeddedJSCRuntime
    try:
        register_provider(TuneHubJSCJCP)
        yield
    finally:
        providers.pop(key, None)
        registry.pop('jsc', None)


def _source(url):
    try:
        if not isinstance(url, str) or len(url.encode('utf-8')) > 16384 or any(ord(c) < 32 for c in url):
            return None
        parts = urlsplit(url)
        if (parts.scheme != 'https' or parts.username is not None or parts.password is not None
                or parts.port not in (None, 443)):
            return None
        if parts.hostname in SC_HOSTS:
            return 'SC'
        if parts.hostname in YT_HOSTS:
            return 'YT'
    except (ValueError, UnicodeError):
        pass
    return None


class _Logger:
    def __init__(self):
        self.warnings = set()

    def debug(self, message):
        pass

    def warning(self, message):
        text = message.lower()
        self.warnings.add('engine_warning')
        if 'ffmpeg' in text or 'ffprobe' in text:
            self.warnings.add('ffmpeg_missing')
        if 'challenge' in text or 'signature' in text or 'javascript runtime' in text:
            self.warnings.add('javascript_runtime_warning')
        if 'impersonat' in text:
            self.warnings.add('impersonation_unavailable')
        if 'older than 90 days' in text:
            self.warnings.add('engine_outdated')

    def error(self, message):
        pass


def _error(code):
    return json.dumps({'ok': False, 'error': code})


def _encode(info, warnings):
    # Match upstream JSON semantics without sanitize_info's git subprocess probe.
    # Playlists were rejected before this point; do not expand arbitrary iterators.
    def fallback(value):
        if isinstance(value, set):
            return list(value)
        return repr(value)

    raw = json.dumps({'ok': True, 'info': info, 'warnings': sorted(warnings)},
                     default=fallback, ensure_ascii=True, allow_nan=False, separators=(',', ':'))
    return raw if len(raw) <= MAX_OUTPUT else _error('output_limit')


# Fixed categories only. Inspect messages locally; never return them.
_DIAGNOSTIC_MARKERS = (
    ('bot_confirmation', ('not a bot', 'not a robot')),
    ('age_restricted', ('confirm your age', 'age-restricted', 'age restricted')),
    ('authentication_required', ('sign in', 'login required', 'login_required', 'log in')),
    ('geo_restricted', ('not available in your country', 'not available in your region', 'not available from your location due to geo restriction', 'geo-restricted')),
    ('rate_limited', ('too many requests', 'rate limit')),
    ('private_video', ('private video', 'video is private')),
    ('members_only', ('members-only', 'members only', 'join this channel')),
    ('video_unavailable', ('video unavailable', 'video is unavailable', 'video has been removed')),
    ('tls_error', ('certificate verify failed', 'certificate verification', 'ssl:', 'sslerror', 'tls handshake')),
    ('network_timeout', ('timed out', 'read timeout', 'connection timeout')),
    ('network_error', ('connection reset', 'connection refused', 'network is unreachable',
                       'name resolution', 'getaddrinfo failed', 'temporary failure in name resolution')),
    ('no_formats', ('no video formats', 'no formats found', 'requested format is not available')),
    ('extractor_parse_error', ('unable to extract', 'failed to parse', 'invalid json')),
)
_DIAGNOSTIC_SITES = frozenset({
    'raise_no_formats', 'raise_login_required', 'raise_geo_restricted',
    '_real_extract', '_extract_player_responses', '_download_webpage',
    '_download_json', '_extract_response', '_extract_player_response',
    '_request_webpage', '_parse_json', 'extract_info',
})


def _failure_diagnostic(stage, exc, js_stats):
    # Never include exception messages, URLs, headers or extracted payloads.
    chain = []
    seen = set()
    pending = [exc]
    status = None
    expected = None
    messages = []
    site = None
    while pending and len(chain) < 6:
        current = pending.pop(0)
        if not isinstance(current, BaseException) or id(current) in seen:
            continue
        seen.add(id(current))
        chain.append(type(current).__name__)
        flag = getattr(current, 'expected', None)
        if type(flag) is bool:
            expected = flag if expected is None else expected or flag
        message = getattr(current, 'orig_msg', None)
        if not isinstance(message, str):
            message = getattr(current, 'msg', None)
        if not isinstance(message, str):
            message = str(current)
        messages.append(message.lower())
        tb = current.__traceback__
        while tb is not None:
            code = tb.tb_frame.f_code
            if '/yt_dlp/' in code.co_filename.replace('\\', '/') and code.co_name in _DIAGNOSTIC_SITES:
                site = code.co_name
            tb = tb.tb_next
        for key in ('status', 'code', 'status_code'):
            value = getattr(current, key, None)
            if type(value) is int and 100 <= value <= 599:
                status = value
                break
        for key in ('cause', '__cause__', 'reason', '__context__'):
            pending.append(getattr(current, key, None))
    category = 'other'
    if stage == 'encode' and isinstance(exc, ValueError) and 'Out of range float values' in str(exc):
        category = 'nonfinite_json'
    elif status == 429:
        category = 'rate_limited'
    else:
        for candidate, markers in _DIAGNOSTIC_MARKERS:
            if any(marker in message for marker in markers for message in messages):
                category = candidate
                break
        if category == 'other' and status is not None:
            category = ('access_denied' if status == 403 else
                        'service_unavailable' if 500 <= status <= 599 else 'http_error')
    return {'stage': stage, 'exception_types': chain, 'http_status': status,
            'category': category, 'expected': expected, 'extractor_site': site, **js_stats}


# Return only fixed codes to production callers. Detailed diagnostics remain opt-in.
_PUBLIC_FAILURES = frozenset({code for code, _ in _DIAGNOSTIC_MARKERS}) | frozenset({
    'access_denied', 'service_unavailable', 'http_error', 'nonfinite_json',
})


def _failure_reply(stage, exc, js_stats, diagnostics=False):
    try:
        detail = _failure_diagnostic(stage, exc, js_stats)
        category = detail['category']
        if stage == 'extract' and category in _PUBLIC_FAILURES:
            code = category
        elif stage == 'encode' and category == 'nonfinite_json':
            code = 'invalid_json'
        elif stage == 'extract' and js_stats['js_errors']:
            code = 'javascript_runtime_error'
        else:
            code = 'engine_failed'
        result = {'ok': False, 'error': code}
        if diagnostics:
            result['diagnostic'] = detail
        return json.dumps(result)
    except Exception:
        return _error('engine_failed')



def extract_json(url, diagnostics=False):
    provider = _source(url)
    if provider is None:
        return _error('unsupported_source')
    logger = _Logger()
    stage = 'import'
    js_stats = {'js_calls': 0, 'js_errors': 0, 'js_exception': None}
    try:
        import _tunehub_jsc as native
        import yt_dlp
        import yt_dlp_ejs
        from yt_dlp.version import __version__
        from yt_dlp.extractor.youtube.jsc.provider import JsChallengeProviderError
        if ((__version__, yt_dlp_ejs.version, native.version()) != _engine_versions
                or (sys.platform == 'ios'
                    and '.'.join(map(str, sys.version_info[:3])) != _python_version)):
            return _error('version_mismatch')

        def run_js(_provider, source):
            js_stats['js_calls'] += 1
            try:
                result = evaluate_output(native, source)
                output = json.loads(result)
                if output.get('type') == 'error' or any(
                        r.get('type') == 'error' for r in output.get('responses', [])):
                    logger.warnings.add('javascript_runtime_warning')
                    js_stats['js_errors'] += 1
                return result
            except Exception as exc:
                js_stats['js_errors'] += 1
                js_stats['js_exception'] = type(exc).__name__
                logger.warnings.add('javascript_runtime_warning')
                raise JsChallengeProviderError(f'Embedded JSC: {type(exc).__name__}') from None

        # The native worker serializes all use of upstream registries.
        stage = 'runtime_hooks'
        with runtime_hooks(native, run_js):
            stage = 'ydl_init'
            with yt_dlp.YoutubeDL({
                'logger': logger, 'quiet': True, 'skip_download': True, 'simulate': True,
                'noplaylist': True, 'playlistend': 1, 'cachedir': False,
                'socket_timeout': 15, 'retries': 1, 'extractor_retries': 1,
                'geo_bypass': False, 'nocheckcertificate': False, 'js_runtimes': {'jsc': {}} if provider == 'YT' else {},
                'remote_components': [], 'plugin_dirs': [],
                'format': 'best/bestvideo+bestaudio/best*',
                'ffmpeg_location': os.path.join(sys.prefix, 'tunehub-no-ffmpeg'),
            }) as ydl:
                stage = 'extract'
                info = ydl.extract_info(url, download=False)
                stage = 'ydl_close'
        stage = 'validate'
        if not isinstance(info, dict):
            if diagnostics:
                return json.dumps({'ok': False, 'error': 'engine_failed',
                                   'diagnostic': {'stage': stage, 'category': 'invalid_info', **js_stats}})
            return _error('engine_failed')
        if info.get('entries') is not None or info.get('_type') in ('playlist', 'multi_video'):
            return _error('playlist_not_supported')
        if not isinstance(info.get('formats'), list) or not info['formats']:
            return _error('no_formats')
        # Raw ephemeral format payload goes directly to Dart, never a log/file.
        stage = 'encode'
        return _encode(info, logger.warnings)
    except Exception as exc:
        return _failure_reply(stage, exc, js_stats, diagnostics)
