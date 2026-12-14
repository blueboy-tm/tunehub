import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/diagnostics/debug_diagnostics.dart';
import 'package:tunehub_app/features/media_extraction/domain/extracted_media.dart';
import 'package:tunehub_app/features/playback/application/playback_diagnostics.dart';
import 'package:tunehub_app/features/playback/data/mpv_diagnostics.dart';

void main() {
  late List<String> messages;

  setUp(() {
    messages = [];
    final original = debugPrint;
    debugPrint = (message, {wrapWidth}) => messages.add(message ?? '');
    addTearDown(() => debugPrint = original);
  });

  test('logs playback metadata and expiry without extractor credentials', () {
    final now = DateTime.utc(2026);
    final expires =
        now.add(const Duration(seconds: 10)).millisecondsSinceEpoch ~/ 1000;
    final media = ExtractedMedia.fromJson({
      'formats': [
        {
          'url':
              'https://audio.example.test/stream?token=signed-secret&expire=$expires',
          'format_id': '251',
          'protocol': 'https',
          'ext': 'webm',
          'acodec': 'opus',
          'vcodec': 'none',
          'abr': 128,
          'tbr': 130,
          'http_headers': {
            'Referer': 'https://source.example.test/?token=header-secret',
            'Authorization': 'Bearer authorization-secret',
          },
          'cookies':
              'sid=cookie-secret; Domain=audio.example.test; Path=/; Secure',
        },
        {
          'url': 'https://audio.example.test/stream?token=signed-secret',
          'format_id': 'unknown-id-secret',
          'ext': 'unknown-container-secret',
          'acodec': 'unknown-codec-secret',
        },
      ],
    }, extractedAt: now);
    for (final format in media.formats) {
      logPlaybackFormat('playback.selected provider=Y', format, now);
    }

    expect(messages.first, contains('provider=Y format_id=251'));
    expect(
      messages.first,
      contains('protocol=https container=webm acodec=opus vcodec=none'),
    );
    expect(messages.first, contains('abr_kbps=128 tbr_kbps=130'));
    expect(messages.first, contains('expiry=expiring'));
    expect(messages.first, contains('headers=[referer] cookies=1'));
    expect(messages.last, contains('format_id=unknown'));
    expect(messages.join(), isNot(contains('secret')));
    expect(messages.join(), isNot(contains('https://')));
  });

  test('preserves useful native wording and strips untrusted log text', () {
    logMpvMessage(
      'ffmpeg',
      'error',
      'HTTP error 403 Forbidden from http://127.0.0.1:4500/relay-secret/0',
    );
    logMpvMessage(
      'ad',
      'error',
      'Failed to initialize a decoder\nCookie: sid=cookie-secret',
    );
    logMpvMessage(
      'cplayer',
      'event',
      'Failed to recognize file format: https://example.test/?sig=signed-secret',
    );
    logMpvMessage(
      'prefix-secret',
      'warn',
      'Authorization: Bearer token-secret; unusual-secret',
    );
    logMpvMessage(
      'stream',
      'debug',
      'Opening http://127.0.0.1:4500/relay-secret/0',
    );
    expect(messages[0], contains('player_http_error HTTP error 403'));
    expect(
      messages[1],
      contains('decoder_error failed to initialize a decoder'),
    );
    expect(
      messages[2],
      contains('unsupported_format failed to recognize file format'),
    );
    expect(
      messages[3],
      contains('component=native category=player_error [details omitted]'),
    );
    expect(
      messages[4],
      contains('level=debug component=stream category=opening'),
    );
    expect(messages.join(), isNot(contains('secret')));
    expect(messages.join(), isNot(contains('http://')));
  });

  test('logs exception types and source frames without arbitrary strings', () {
    debugDiagnosticError(
      'relay.hls_manifest_rewrite',
      const FormatException('Authorization: Bearer exception-secret'),
      StackTrace.fromString(
        '#0      PlaybackHttpSession._serveMedia (package:tunehub_app/features/playback/data/playback_http_session.dart:123:5)\n'
        '#1      secret (https://example.test/?sig=stack-secret)\n'
        'Cookie: sid=stack-secret',
      ),
      category: 'relay_error',
    );
    expect(
      messages.single,
      contains('failure=relay_error exception=FormatException'),
    );
    expect(messages.single, contains('PlaybackHttpSession._serveMedia'));
    expect(messages.single, isNot(contains('secret')));
  });
}
