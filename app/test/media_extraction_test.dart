import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extractor.dart';
import 'package:tunehub_app/features/media_extraction/data/desktop_ytdlp_backend.dart';
import 'package:tunehub_app/features/media_extraction/domain/extracted_media.dart';

class FakeBackend implements ExtractionBackend {
  int calls = 0;
  Uri? lastUrl;
  String? lastCookieFile;
  final completer = Completer<ExtractionPayload>();
  @override
  Future<ExtractionPayload> extract(Uri url, {String? cookieFile}) {
    calls++;
    lastUrl = url;
    lastCookieFile = cookieFile;
    return completer.future;
  }
}

const fixture = <String, dynamic>{
  'id': 'example',
  'title': 'آزمایشی',
  'http_headers': {'User-Agent': 'common', 'Cookie': 'secret'},
  'formats': [
    {
      'format_id': 'sb0',
      'url': 'https://example.org/story',
      'protocol': 'mhtml',
    },
    {
      'format_id': '233',
      'url': 'https://example.org/playlist.m3u8',
      'protocol': 'm3u8_native',
      'resolution': 'audio only',
      'vcodec': 'none',
      'acodec': null,
    },
    {
      'format_id': '251',
      'url': 'https://example.org/audio?expire=1797121042',
      'vcodec': 'none',
      'acodec': 'opus',
      'abr': 135.4,
      'http_headers': {'user-agent': 'format', 'Authorization': 'secret'},
    },
    {
      'format_id': '399',
      'url': 'https://example.org/video',
      'vcodec': 'av01',
      'acodec': 'none',
    },
    {
      'format_id': '18',
      'url': 'https://example.org/combined',
      'vcodec': 'avc1',
      'acodec': 'aac',
    },
    {'format_id': 'invalid', 'url': 'file:///etc/passwd'},
  ],
};

void main() {
  test(
    'keeps raw formats and derives safe format-specific playback headers',
    () {
      final media = ExtractedMedia.fromJson(
        fixture,
        extractedAt: DateTime.utc(2026),
      );
      expect(media.title, 'آزمایشی');
      expect((media.raw['formats'] as List).length, 6);
      expect(media.formats.map((f) => f.id), ['233', '251', '399', '18']);
      expect(media.formats.map((f) => f.kind), [
        MediaFormatKind.audio,
        MediaFormatKind.audio,
        MediaFormatKind.video,
        MediaFormatKind.combined,
      ]);
      expect(media.formats.first.isHls, isTrue);
      expect(media.formats[1].httpHeaders, {'user-agent': 'format'});
      expect(media.formats[1].audioBitrate, 135.4);
      expect(media.formats[1].expiresAt?.millisecondsSinceEpoch, 1797121042000);
    },
  );

  test(
    'changed extraction JSON fails with no_formats instead of inventing playable media',
    () async {
      for (final formats in [
        null,
        {'new_format_map': []},
        [
          {
            'format_id': 'invalid',
            'url': 'file:///etc/passwd',
            'acodec': 'aac',
          },
          {'format_id': 'missing_url', 'vcodec': 'none', 'acodec': 'opus'},
          {
            'format_id': 'storyboard',
            'url': 'https://example.org/board',
            'protocol': 'mhtml',
          },
        ],
      ]) {
        final backend = FakeBackend();
        final extractor = MediaExtractor(
          backend: backend,
          providerEnabled: (_) => true,
          policyGeneration: () => 0,
        );
        final result = extractor.extractUrl(
          'https://www.youtube.com/watch?v=example',
          provider: 'Y',
        );
        final expectation = expectLater(
          result,
          throwsA(
            isA<ExtractionException>().having(
              (e) => e.code,
              'code',
              'no_formats',
            ),
          ),
        );
        backend.completer.complete(
          ExtractionPayload({
            'id': 'example',
            'title': 'fixture',
            'formats': formats,
          }),
        );
        await expectation;
      }
    },
  );

  test(
    'earlier CloudFront policy expiry wins, malformed policies are ignored',
    () {
      final policy = base64
          .encode(
            utf8.encode(
              jsonEncode({
                'Statement': [
                  {
                    'Condition': {
                      'DateLessThan': {'AWS:EpochTime': 1797100927},
                    },
                  },
                ],
              }),
            ),
          )
          .replaceAll('+', '-')
          .replaceAll('=', '_')
          .replaceAll('/', '~');
      final uri = Uri.https('example.org', '/playlist.m3u8', {
        'expires': '1797108007',
        'Policy': policy,
      });
      expect(mediaUrlExpiry(uri)?.millisecondsSinceEpoch, 1797100927000);
      expect(
        mediaUrlExpiry(
          Uri.parse('https://example.org/expire/1797121042/x'),
        )?.millisecondsSinceEpoch,
        1797121042000,
      );
      expect(
        mediaUrlExpiry(Uri.parse('https://example.org/?Policy=garbage')),
        isNull,
      );
    },
  );

  test('unknown or disabled sources do not start extraction', () async {
    final backend = FakeBackend();
    final extractor = MediaExtractor(
      backend: backend,
      providerEnabled: (p) => p != 'SC',
      policyGeneration: () => 0,
    );
    for (final (url, provider, code) in [
      ('https://soundcloud.com/a/b', 'SC', 'provider_disabled'),
      ('https://youtube.com.evil.example/watch?v=x', 'Y', 'unsupported_source'),
      ('https://open.spotify.com/track/x', 'Spotify', 'unsupported_source'),
      ('https://user:pass@youtube.com/watch?v=x', 'Y', 'unsupported_source'),
    ]) {
      await expectLater(
        extractor.extractUrl(url, provider: provider),
        throwsA(isA<ExtractionException>().having((e) => e.code, 'code', code)),
      );
    }
    expect(backend.calls, 0);
  });

  test(
    'passes only explicitly selected primary track and its cookie path',
    () async {
      final backend = FakeBackend();
      final extractor = MediaExtractor(
        backend: backend,
        providerEnabled: (_) => true,
        policyGeneration: () => 0,
        cookieFileFor: (p) => '/private/$p.cookies',
      );
      final item = MusicItem(
        kind: MusicKind.track,
        name: 'Test',
        links: {
          'Y': 'https://www.youtube.com/watch?v=example',
          'SC': 'https://soundcloud.com/a/b',
        },
      );
      final result = extractor.extractItem(item, 'Y');
      backend.completer.complete(const ExtractionPayload(fixture));
      expect((await result).cookieFile, '/private/Y.cookies');
      expect(backend.lastUrl.toString(), item.links['Y']);
      expect(backend.lastCookieFile, '/private/Y.cookies');
      expect(backend.calls, 1);
    },
  );

  test(
    'discards results on policy changes and rejects concurrent work',
    () async {
      final backend = FakeBackend();
      var generation = 0;
      final extractor = MediaExtractor(
        backend: backend,
        providerEnabled: (_) => true,
        policyGeneration: () => generation,
      );
      final future = extractor.extractUrl(
        'https://youtu.be/example',
        provider: 'Y',
      );
      final expectation = expectLater(
        future,
        throwsA(
          isA<ExtractionException>().having(
            (e) => e.code,
            'code',
            'policy_changed',
          ),
        ),
      );
      await expectLater(
        extractor.extractUrl('https://youtu.be/example2', provider: 'Y'),
        throwsA(
          isA<ExtractionException>().having((e) => e.code, 'code', 'busy'),
        ),
      );
      generation++;
      backend.completer.complete(const ExtractionPayload(fixture));
      await expectation;
      expect(backend.calls, 1);
    },
  );

  test(
    'keeps Windows paths with spaces and drive colon in single arguments',
    () {
      const deno = r'C:\Program Files\TuneHub\runtime\deno.exe';
      const cookies = r'C:\Users\Example\private cookies.txt';
      final args = DesktopYtDlpBackend().arguments(
        Uri.parse('https://youtu.be/example'),
        denoPath: deno,
        cookieFile: cookies,
      );
      expect(args[args.indexOf('--js-runtimes') + 1], 'deno:$deno');
      expect(args[args.indexOf('--cookies') + 1], cookies);
    },
  );

  test('desktop errors preserve the actual fatal category without raw data', () {
    const cases = {
      'ERROR: Sign in to confirm you are not a bot': 'bot_confirmation',
      'ERROR: Sign in to access this media': 'authentication_required',
      'ERROR: HTTP Error 429: Too Many Requests': 'rate_limited',
      'ERROR: HTTP Error 403: Forbidden': 'access_denied',
      'ERROR: HTTP Error 503: Service Unavailable': 'service_unavailable',
      'ERROR: certificate verify failed': 'tls_error',
      'ERROR: connection reset': 'network_error',
      'ERROR: timed out': 'network_timeout',
      'ERROR: This video is not available from your location due to geo restriction':
          'geo_restricted',
      'ERROR: No video formats found': 'no_formats',
      'WARNING: sign in to confirm you are not a bot\nERROR: unrelated failure':
          'engine_failed',
      'ERROR: unknown https://private.example/token': 'engine_failed',
    };
    for (final entry in cases.entries) {
      final code = DesktopYtDlpBackend.classifyFailure(entry.key);
      expect(code, entry.value);
      expect(
        ExtractionException(code).toString(),
        isNot(contains('private.example')),
      );
    }
    expect(
      const ExtractionException('bot_confirmation').message,
      contains('human verification'),
    );
  });

  test('uses separate CLI arguments, no download or automatic update', () {
    final url = Uri.parse('https://www.youtube.com/watch?v=example&x=1');
    final args = DesktopYtDlpBackend().arguments(
      url,
      denoPath: '/trusted/deno',
      cookieFile: '/private/file with spaces.txt',
    );
    expect(
      args,
      containsAll([
        '--ignore-config',
        '--skip-download',
        '--dump-single-json',
        '--cookies',
        '/private/file with spaces.txt',
        'deno:/trusted/deno',
      ]),
    );
    expect(args.sublist(args.length - 2), ['--', url.toString()]);
    expect(
      args,
      containsAll([
        '--no-update',
        '--no-plugin-dirs',
        '--no-remote-components',
        '--no-js-runtimes',
      ]),
    );
    expect(args, isNot(contains('-U')));
    expect(
      args.sublist(args.indexOf('--encoding'), args.indexOf('--encoding') + 2),
      ['--encoding', 'utf-8'],
    );
  });
}
