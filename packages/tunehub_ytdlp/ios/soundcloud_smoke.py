"""Fixed development-only metadata extraction; never download media."""

import importlib
import os
import sys
import time
from urllib.parse import urlsplit

URL = 'https://soundcloud.com/reza-pishro-rail/mirrors'
VERSION = '2026.12.06'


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
        elif 'impersonat' in text:
            self.warnings.add('impersonation_unavailable')
        else:
            self.warnings.add('warning_present')

    def error(self, message):
        self.errors += 1


def run():
    logger = _Logger()
    start = time.monotonic()
    stage = 'import'
    try:
        yt_dlp = importlib.import_module('yt_dlp')
        version = importlib.import_module('yt_dlp.version').__version__
        if version != VERSION:
            return {'ok': False, 'stage': stage, 'error': 'version_mismatch'}
        stage = 'extract'
        options = {
            'logger': logger,
            'quiet': True,
            'no_warnings': False,
            'skip_download': True,
            'simulate': True,
            'noplaylist': True,
            'cachedir': False,
            'socket_timeout': 15,
            'retries': 0,
            'extractor_retries': 0,
            'nocheckcertificate': False,
            'js_runtimes': {},
            'remote_components': [],
            'format': 'best/bestvideo+bestaudio/best*',
            'ffmpeg_location': os.path.join(sys.prefix, 'tunehub-no-ffmpeg'),
            'plugin_dirs': [],
        }
        with yt_dlp.YoutubeDL(options) as ydl:
            info = ydl.extract_info(URL, download=False)
        stage = 'validate'
        formats = info.get('formats') or []
        # Only counts/IDs and codec metadata, never signed media URLs or headers.
        audio = [f for f in formats if f.get('acodec') not in (None, 'none')
                 and f.get('vcodec') == 'none' and not f.get('has_drm')
                 and urlsplit(f.get('url') or '').scheme in ('http', 'https')]
        return {
            'ok': bool(audio) and info.get('extractor_key') == 'Soundcloud',
            'version': version, 'platform': sys.platform,
            'extractor': info.get('extractor_key'), 'id': info.get('id'),
            'raw_formats': len(formats), 'audio_formats': len(audio),
            'format_ids': [f.get('format_id') for f in audio],
            'warnings': sorted(logger.warnings), 'errors': logger.errors,
            'elapsed_ms': round((time.monotonic() - start) * 1000),
        }
    except Exception as exc:
        # The exception text can contain provider URLs or tokens. Keep it private.
        cause = getattr(exc, 'cause', None) or exc.__cause__
        return {'ok': False, 'stage': stage, 'error': type(exc).__name__,
                'cause': type(cause).__name__ if cause is not None else None,
                'warnings': sorted(logger.warnings), 'errors': logger.errors,
                'elapsed_ms': round((time.monotonic() - start) * 1000)}
