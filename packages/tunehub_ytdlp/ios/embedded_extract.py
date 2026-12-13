"""Pinned metadata-only adapter for the iOS native worker; no CLI or runtime downloads."""
import json
import os
import sys
from urllib.parse import urlsplit

VERSION = '2026.12.06'
EJS_VERSION = '0.9.0'
QUICKJS_VERSION = '0.18.0'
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


def extract_json(url):
    provider = _source(url)
    if provider is None:
        return _error('unsupported_source')
    logger = _Logger()
    try:
        import _tunehub_quickjs as native
        import yt_dlp
        import yt_dlp_ejs
        from yt_dlp.version import __version__
        from yt_dlp.globals import supported_js_runtimes
        from yt_dlp.utils._jsruntime import JsRuntime, JsRuntimeInfo
        from yt_dlp.extractor.youtube.jsc._builtin.quickjs import QuickJSJCP
        from yt_dlp.extractor.youtube.jsc.provider import JsChallengeProviderError
        if (__version__, yt_dlp_ejs.version, native.version()) != (VERSION, EJS_VERSION, QUICKJS_VERSION):
            return _error('version_mismatch')

        class EmbeddedQuickJS(JsRuntime):
            def _info(self):
                return JsRuntimeInfo('quickjs-ng', '<embedded>', native.version(), (0, 18, 0))

        def run_js(_provider, source):
            try:
                result = evaluate_output(native, source)
                output = json.loads(result)
                if output.get('type') == 'error' or any(
                        r.get('type') == 'error' for r in output.get('responses', [])):
                    logger.warnings.add('javascript_runtime_warning')
                return result
            except Exception as exc:
                logger.warnings.add('javascript_runtime_warning')
                raise JsChallengeProviderError(f'Embedded QuickJS: {type(exc).__name__}') from None

        # Preserve upstream EJS checks. Both private hooks are restored even on error.
        # Native worker serializes all use of these globals.
        previous_runtime = supported_js_runtimes.value['quickjs']
        previous_runner = QuickJSJCP._run_js_runtime
        try:
            supported_js_runtimes.value['quickjs'] = EmbeddedQuickJS
            QuickJSJCP._run_js_runtime = run_js
            with yt_dlp.YoutubeDL({
                'logger': logger, 'quiet': True, 'skip_download': True, 'simulate': True,
                'noplaylist': True, 'playlistend': 1, 'cachedir': False,
                'socket_timeout': 15, 'retries': 1, 'extractor_retries': 1,
                'nocheckcertificate': False, 'js_runtimes': {'quickjs': {}} if provider == 'YT' else {},
                'remote_components': [], 'plugin_dirs': [],
                'ffmpeg_location': os.path.join(sys.prefix, 'tunehub-no-ffmpeg'),
            }) as ydl:
                info = ydl.extract_info(url, download=False)
        finally:
            QuickJSJCP._run_js_runtime = previous_runner
            supported_js_runtimes.value['quickjs'] = previous_runtime
        if not isinstance(info, dict):
            return _error('engine_failed')
        if info.get('entries') is not None or info.get('_type') in ('playlist', 'multi_video'):
            return _error('playlist_not_supported')
        if not isinstance(info.get('formats'), list) or not info['formats']:
            return _error('no_formats')
        # Raw ephemeral format payload goes directly to Dart, never a log/file.
        return _encode(info, logger.warnings)
    except Exception:
        return _error('engine_failed')
