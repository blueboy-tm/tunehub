"""Development-only metadata smoke test using upstream EJS and embedded QuickJS."""
import json
import os
import sys
import time
from urllib.parse import urlsplit

URL = 'https://music.youtube.com/watch?v=qyP_Vi_DHIQ'
VERSION = '2026.12.06'
EJS_VERSION = '0.9.0'

from tunehub_embedded_extract import evaluate_output


def _error_category(error):
    # Never emit the original message (it may contain player or URL data).
    if isinstance(error, TimeoutError):
        return 'timeout'
    if isinstance(error, MemoryError):
        return 'out_of_memory'
    text = str(error).lower()
    for category, markers in (
        ('stack_overflow', ('stack overflow', 'stack_overflow', 'recursion')),
        ('out_of_memory', ('out of memory', 'out_of_memory')),
        ('console_contract', ('console_contract', 'expected one ejs result')),
        ('output_limit', ('output too large',)),
        ('input_limit', ('input too large',)),
        ('reference_error', ('referenceerror', 'reference_error', 'not defined')),
        ('syntax_error', ('syntaxerror', 'syntax_error')),
        ('type_error', ('typeerror', 'type_error', 'not a function')),
        ('range_error', ('rangeerror', 'range_error')),
        ('solver_no_match', ('no match', 'not found', 'could not find', 'failed to find')),
    ):
        if any(marker in text for marker in markers):
            return category
    return 'other'


class _Logger:
    def __init__(self):
        self.warnings = set()
        self.errors = 0

    def debug(self, message):
        pass

    def warning(self, message):
        text = message.lower()
        if 'ffmpeg' in text or 'ffprobe' in text:
            self.warnings.add('ffmpeg_missing')
        elif 'challenge' in text or 'signature' in text:
            self.warnings.add('js_challenge_warning')
        elif 'impersonat' in text:
            self.warnings.add('impersonation_unavailable')
        else:
            self.warnings.add('warning_present')

    def error(self, message):
        self.errors += 1


def run():
    start = time.monotonic()
    logger = _Logger()
    stage = 'import'
    stats = {'js_calls': 0, 'js_successful_responses': 0, 'js_errors': 0, 'js_ms': 0,
             'js_diagnostics': []}
    try:
        import _tunehub_quickjs as native
        import yt_dlp
        import yt_dlp_ejs
        from yt_dlp.version import __version__ as version
        from yt_dlp.globals import supported_js_runtimes
        from yt_dlp.utils._jsruntime import JsRuntime, JsRuntimeInfo
        from yt_dlp.extractor.youtube.jsc._builtin.quickjs import QuickJSJCP
        from yt_dlp.extractor.youtube.jsc.provider import JsChallengeProviderError
        if (version, yt_dlp_ejs.version, native.version()) != (VERSION, EJS_VERSION, '0.18.0'):
            return {'ok': False, 'stage': stage, 'error': 'version_mismatch'}
        stage = 'console'
        if json.loads(evaluate_output(native, 'console.log(JSON.stringify({ok:true}));')) != {'ok': True}:
            return {'ok': False, 'stage': stage, 'error': 'console_contract'}

        class EmbeddedQuickJS(JsRuntime):
            def _info(self):
                return JsRuntimeInfo('quickjs-ng', '<embedded>', native.version(), (0, 18, 0))

        def run_js(provider, source):
            stats['js_calls'] += 1
            js_start = time.monotonic()
            diagnostic = {'source_bytes': len(source.encode('utf-8')), 'stage': 'native_eval'}
            stats['js_diagnostics'].append(diagnostic)
            try:
                result = evaluate_output(native, source)
                diagnostic['output_bytes'] = len(result.encode('utf-8'))
                diagnostic['stage'] = 'json_decode'
                output = json.loads(result)
                diagnostic['stage'] = 'solver_result'
                responses = output.get('responses', [])
                successful = sum(response.get('type') != 'error' and bool(response.get('data'))
                                 for response in responses)
                failed = [response for response in responses
                          if response.get('type') == 'error']
                stats['js_successful_responses'] += successful
                diagnostic['response_count'] = len(responses)
                diagnostic['success_count'] = successful
                diagnostic['failed_count'] = len(failed)
                diagnostic['result_type'] = ('error' if output.get('type') == 'error'
                                             else 'response')
                if output.get('type') == 'error':
                    stats['js_errors'] += 1
                    diagnostic['category'] = _error_category(output.get('error', ''))
                if failed:
                    stats['js_errors'] += len(failed)
                    diagnostic['response_error_categories'] = sorted({
                        _error_category(response.get('error', '')) for response in failed})
                if not successful and not failed and output.get('type') != 'error':
                    diagnostic['category'] = 'empty_solver_response'
                return result
            except Exception as exc:
                stats['js_errors'] += 1
                diagnostic['exception_type'] = type(exc).__name__
                diagnostic['category'] = _error_category(exc)
                raise JsChallengeProviderError(f'Embedded QuickJS: {type(exc).__name__}') from None
            finally:
                diagnostic['elapsed_ms'] = round((time.monotonic() - js_start) * 1000)
                stats['js_ms'] += diagnostic['elapsed_ms']

        stage = 'extract'
        # Private upstream interfaces, pinned to VERSION; restore even on failure.
        # All calls are serialized by the native worker. EJS script/hash validation
        # and extraction logic remain unchanged; only the runtime transport differs.
        previous_runtime = supported_js_runtimes.value['quickjs']
        previous_runner = QuickJSJCP._run_js_runtime
        try:
            supported_js_runtimes.value['quickjs'] = EmbeddedQuickJS
            QuickJSJCP._run_js_runtime = run_js
            with yt_dlp.YoutubeDL({
                'logger': logger, 'quiet': True, 'skip_download': True,
                'simulate': True, 'noplaylist': True, 'cachedir': False,
                'socket_timeout': 15, 'retries': 0, 'extractor_retries': 0,
                'nocheckcertificate': False, 'js_runtimes': {'quickjs': {}},
                'remote_components': [], 'plugin_dirs': [],
                'format': 'best/bestvideo+bestaudio/best*',
                'ffmpeg_location': os.path.join(sys.prefix, 'tunehub-no-ffmpeg'),
            }) as ydl:
                info = ydl.extract_info(URL, download=False)
        finally:
            QuickJSJCP._run_js_runtime = previous_runner
            supported_js_runtimes.value['quickjs'] = previous_runtime
        stage = 'validate'
        formats = info.get('formats') or []
        audio = [f for f in formats if f.get('acodec') not in (None, 'none')
                 and f.get('vcodec') == 'none' and not f.get('has_drm')
                 and urlsplit(f.get('url') or '').scheme in ('http', 'https')]
        return {'ok': bool(audio) and info.get('id') == 'qyP_Vi_DHIQ'
                and stats['js_successful_responses'] > 0 and stats['js_errors'] == 0,
                'version': version, 'ejs': yt_dlp_ejs.version, 'quickjs': native.version(),
                'platform': sys.platform, 'id': info.get('id'),
                'raw_formats': len(formats), 'audio_formats': len(audio),
                'format_ids': [f.get('format_id') for f in audio],
                **stats, 'warnings': sorted(logger.warnings), 'errors': logger.errors,
                'elapsed_ms': round((time.monotonic() - start) * 1000)}
    except Exception as exc:
        cause = getattr(exc, 'cause', None) or exc.__cause__
        return {'ok': False, 'stage': stage, 'error': type(exc).__name__,
                'cause': type(cause).__name__ if cause is not None else None,
                **stats, 'warnings': sorted(logger.warnings), 'errors': logger.errors,
                'elapsed_ms': round((time.monotonic() - start) * 1000)}
