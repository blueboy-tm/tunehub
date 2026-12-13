import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extractor.dart';
import 'package:tunehub_app/features/media_extraction/data/android_ytdlp_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dev.tunehub/media_extraction');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final url = Uri.parse('https://music.youtube.com/watch?v=example');
  Matcher failure(String code) => isA<ExtractionException>().having((e) => e.code, 'code', code);
  String reply() => jsonEncode({'ok': true, 'info': {'id': 'example', 'formats': [
    {'format_id': '251', 'url': 'https://example.org/audio', 'vcodec': 'none', 'acodec': 'opus'},
  ]}, 'warnings': ['ffmpeg_missing', 'private arbitrary message']});
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('returns raw format payload and only fixed warning categories', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'extract');
      expect(call.arguments, {'url': url.toString()});
      return reply();
    });
    final payload = await AndroidYtDlpBackend().extract(url);
    expect(payload.json['id'], 'example');
    expect(payload.warnings, ['ffmpeg_missing']);
  });

  test('rejects unsupported input and explicit cookie file before native work', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => fail('unexpected native call'));
    final backend = AndroidYtDlpBackend();
    await expectLater(backend.extract(Uri.parse('https://example.org/a')), throwsA(failure('unsupported_source')));
    await expectLater(backend.extract(url, cookieFile: '/private/cookies'), throwsA(failure('cookies_not_supported')));
  });

  test('maps malformed and unknown native errors to fixed codes', () async {
    final backend = AndroidYtDlpBackend();
    for (final (raw, code) in [('not-json', 'invalid_json'), ('{"ok":false,"error":"secret"}', 'engine_failed'),
      ('{"ok":false,"error":"output_limit"}', 'output_limit')]) {
      messenger.setMockMethodCallHandler(channel, (_) async => raw);
      await expectLater(backend.extract(url), throwsA(failure(code)));
    }
  });

  test('preserves safe provider failures in production replies', () async {
    final backend = AndroidYtDlpBackend();
    for (final code in ExtractionException.providerCodes) {
      messenger.setMockMethodCallHandler(channel, (_) async =>
        jsonEncode({'ok': false, 'error': code}));
      await expectLater(backend.extract(url), throwsA(failure(code)));
    }
    messenger.setMockMethodCallHandler(channel, (_) async =>
      jsonEncode({'ok': false, 'error': 'https://private.example/token'}));
    await expectLater(backend.extract(url), throwsA(failure('engine_failed')));
  });

  test('timeout leaves native work busy until completion', () async {
    final pending = Completer<String>();
    messenger.setMockMethodCallHandler(channel, (_) => pending.future);
    final backend = AndroidYtDlpBackend(timeout: const Duration(milliseconds: 20));
    await expectLater(backend.extract(url), throwsA(failure('timeout')));
    await expectLater(backend.extract(url), throwsA(failure('busy')));
    pending.complete(reply());
    await Future<void>.delayed(const Duration(milliseconds: 10));
    messenger.setMockMethodCallHandler(channel, (_) async => reply());
    expect((await backend.extract(url)).json['id'], 'example');
  });
}
