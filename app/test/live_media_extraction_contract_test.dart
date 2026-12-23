// Opt-in metadata extraction only, never download or play media.
// TUNEHUB_LIVE_EXTRACTION=1 TUNEHUB_RUNTIME_DIR=/path/to/tunehub-runtime flutter test --no-pub test/live_media_extraction_contract_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extractor.dart';
import 'package:tunehub_app/features/media_extraction/data/desktop_ytdlp_backend.dart';
import 'package:tunehub_app/features/media_extraction/domain/extracted_media.dart';

/// Same bundled executable, parser and failure taxonomy as the app. The
/// diagnostic is deliberately stricter: one attempt, no geo workaround,
/// no account cookies. Never reveal media URLs or raw extractor responses.
class ContractBackend extends DesktopYtDlpBackend {
  ContractBackend(Directory dir)
    : super(runtimeDirectory: dir, timeout: const Duration(seconds: 40));
  @override
  List<String> arguments(
    Uri url, {
    required String denoPath,
    String? cookieFile,
  }) {
    final args = super.arguments(url, denoPath: denoPath);
    args.remove('--geo-bypass');
    for (final flag in ['--retries', '--extractor-retries']) {
      final index = args.indexOf(flag);
      if (index >= 0) args[index + 1] = '0';
    }
    return args;
  }
}

void main() {
  final enabled = Platform.environment['TUNEHUB_LIVE_EXTRACTION'] == '1';
  final configured = Platform.environment['TUNEHUB_RUNTIME_DIR'];
  final dir = Directory(
    configured ??
        'build/macos/Build/Products/Debug/TuneHub.app/Contents/Resources/tunehub-runtime',
  );
  ContractBackend? backend;
  var bundleUnavailable = false, youtubeFailed = false;
  group('LIVE bundled extraction metadata contracts', () {
    test('bundled runtime can be located and verified', () async {
      expect(
        await dir.exists(),
        true,
        reason:
            '[RUNTIME] build the Mac app or set TUNEHUB_RUNTIME_DIR to the bundled runtime folder',
      );
      backend = ContractBackend(dir);
      try {
        final info = await backend!.runtimeInfo();
        expect(info.ytDlpVersion, isNotEmpty);
        expect(info.denoVersion, isNotEmpty);
        stdout.writeln(
          '[RUNTIME OK] bundled extraction runtime versions verified',
        );
      } on ExtractionException catch (e) {
        bundleUnavailable = true;
        fail('[RUNTIME] ${e.code}');
      }
    });
    for (final (provider, url, expectedId) in [
      ('Y', 'https://www.youtube.com/watch?v=r6qM8uSNjjU', 'r6qM8uSNjjU'),
      ('YM', 'https://music.youtube.com/watch?v=r6qM8uSNjjU', 'r6qM8uSNjjU'),
      ('SC', 'https://soundcloud.com/reza-pishro-rail/mirrors', null),
    ]) {
      test(
        '$provider public source extraction: playable audio metadata, no download',
        () async {
          if (backend == null || bundleUnavailable) {
            markTestSkipped('Runtime preflight failed');
            return;
          }
          if (provider == 'YM' && youtubeFailed) {
            markTestSkipped(
              'Earlier YouTube extraction failed; no repeat request to same service',
            );
            return;
          }
          final extractor = MediaExtractor(
            backend: backend!,
            providerEnabled: (_) => true,
            policyGeneration: () => 0,
          );
          try {
            final result = await extractor.extractUrl(url, provider: provider);
            expect(
              result.id,
              isNotNull,
              reason: '[SCHEMA] extracted ID missing',
            );
            if (expectedId != null) {
              expect(
                result.id,
                expectedId,
                reason: '[IDENTITY] extracted video ID changed',
              );
            }
            expect(
              result.title,
              isNotEmpty,
              reason: '[SCHEMA] extractor title missing',
            );
            expect(
              result.formats.any(
                (f) =>
                    !f.hasDrm &&
                    !f.isPreview &&
                    (f.kind == MediaFormatKind.audio ||
                        f.kind == MediaFormatKind.combined) &&
                    f.id.isNotEmpty &&
                    f.url.scheme == 'https' &&
                    f.url.userInfo.isEmpty,
              ),
              true,
              reason: '[SCHEMA/COVERAGE] no clear non-preview audio format',
            );
            stdout.writeln(
              '[OK] $provider format count=${result.formats.length}',
            );
          } on ExtractionException catch (e) {
            if (provider == 'Y') youtubeFailed = true;
            fail('[EXTRACTION $provider] ${e.code}');
          } catch (e) {
            if (provider == 'Y') youtubeFailed = true;
            if (e is TestFailure) rethrow;
            fail('[EXTRACTION $provider] ${e.runtimeType}');
          }
        },
        timeout: const Timeout(Duration(seconds: 50)),
      );
    }
  }, skip: enabled ? false : 'Opt-in: set TUNEHUB_LIVE_EXTRACTION=1');
}
