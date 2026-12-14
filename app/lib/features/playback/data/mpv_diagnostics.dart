import 'package:flutter/foundation.dart';

import '../../../core/diagnostics/debug_diagnostics.dart';

// Print only known native wording. FFmpeg and mpv can echo URLs, request
// headers, manifest text and opaque paths in both debug and error messages.
const _messages = <String, String>{
  'failed to recognize file format': 'unsupported_format',
  'unrecognized file format': 'unsupported_format',
  'invalid data found when processing input': 'unsupported_format',
  'protocol not found': 'unsupported_format',
  'protocol not on whitelist': 'unsupported_format',
  'no video or audio streams selected': 'unsupported_format',
  'no audio streams': 'unsupported_format',
  'decoder not found': 'decoder_error',
  'unsupported codec': 'decoder_error',
  'could not find codec parameters': 'decoder_error',
  'failed to initialize a decoder': 'decoder_error',
  'error while opening decoder': 'decoder_error',
  'error while decoding': 'decoder_error',
  'error decoding audio': 'decoder_error',
  'failed to decode': 'decoder_error',
  'could not open codec': 'decoder_error',
  'failed to initialize audio driver': 'audio_output_error',
  'could not open/initialize audio device': 'audio_output_error',
  'connection refused': 'network_error',
  'connection reset by peer': 'network_error',
  'connection timed out': 'network_timeout',
  'operation timed out': 'network_timeout',
  'network is unreachable': 'network_error',
  'failed to resolve hostname': 'network_error',
  'could not resolve host': 'network_error',
  'input/output error': 'player_io_error',
  'loading failed': 'player_error',
  'cannot open file': 'player_io_error',
  'failed to open': 'player_io_error',
  'opening ': 'opening',
  'detected file format': 'demux',
  'trying to open decoder': 'decoder',
  'selected codec': 'decoder',
  'starting playback': 'playing',
  'end of file': 'end_of_file',
};
final _httpStatus = RegExp(
  r'\b(?:http error|server returned) ([45][0-9]{2})\b',
);

void logMpvMessage(String prefix, String level, String message) {
  if (!kDebugMode) return;
  final component =
      const {
        'cplayer',
        'stream',
        'file',
        'ffmpeg',
        'ffmpeg/demuxer',
        'demux',
        'lavf',
        'ad',
        'vd',
        'ao',
        'ao/alsa',
        'ao/pipewire',
        'ao/pulse',
      }.contains(prefix)
      ? prefix
      : 'native';
  final severity =
      const {
        'fatal',
        'error',
        'warn',
        'info',
        'v',
        'debug',
        'event',
      }.contains(level)
      ? level
      : 'unknown';
  final lower = message.toLowerCase();
  final status = _httpStatus.firstMatch(lower);
  if (status != null) {
    debugDiagnostic(
      'player.mpv',
      () =>
          'level=$severity component=$component category=player_http_error HTTP error ${status[1]}',
    );
    return;
  }
  for (final entry in _messages.entries) {
    if (lower.contains(entry.key)) {
      debugDiagnostic(
        'player.mpv',
        () =>
            'level=$severity component=$component category=${entry.value} ${entry.key.trimRight()}',
      );
      return;
    }
  }
  if (const {'fatal', 'error', 'warn', 'event'}.contains(severity)) {
    final category = const {'ad', 'vd'}.contains(component)
        ? 'decoder_error'
        : 'player_error';
    debugDiagnostic(
      'player.mpv',
      () =>
          'level=$severity component=$component category=$category [details omitted]',
    );
  }
}
