// Explicit developer-only alternate Flutter entrypoint. Never used by main.dart.
// Build a separate release test app, then rebuild the normal entrypoint.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extractor.dart';
import 'package:tunehub_app/features/media_extraction/data/desktop_ytdlp_backend.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isMacOS) {
    stderr.writeln('macOS smoke entrypoint only');
    exit(64);
  }
  final backend = DesktopYtDlpBackend(diagnostic: (code, categories) {
    stdout.writeln('Engine: exit=$code categories=${categories.join(',')}');
  });
  final extractor = MediaExtractor(
    backend: backend,
    providerEnabled: (_) => true,
    policyGeneration: () => 0,
  );
  try {
    final runtime = await backend.runtimeInfo();
    stdout.writeln('Runtime: ${runtime.target} / ${runtime.ytDlpVersion} / ${runtime.denoVersion}');
    final successes = <String, int>{'SC': 0, 'YM': 0};
    for (var round = 1; round <= 5; round++) {
      for (final (provider, url) in [
        ('SC', 'https://soundcloud.com/reza-pishro-rail/mirrors'),
        ('YM', 'https://music.youtube.com/watch?v=qyP_Vi_DHIQ'),
      ]) {
        final timer = Stopwatch()..start();
        stdout.writeln('Attempt: $provider #$round');
        try {
          final result = await extractor.extractUrl(url, provider: provider);
          timer.stop();
          stdout.writeln('$provider #$round: ${timer.elapsedMilliseconds}ms, '
              'formats=${result.formats.length}, warnings=${result.warnings.join(',')}');
          if (result.formats.isNotEmpty) {
            successes[provider] = successes[provider]! + 1;
          }
        } on ExtractionException catch (error) {
          timer.stop();
          stdout.writeln('$provider #$round: ${timer.elapsedMilliseconds}ms, failed=${error.code}');
        }
        await stdout.flush();
      }
    }
    stdout.writeln('Summary: SC=${successes['SC']}/5 YM=${successes['YM']}/5');
    await stdout.flush();
    exit(successes.values.every((count) => count == 5) ? 0 : 1);
  } on ExtractionException catch (error) {
    stderr.writeln(error);
    exit(1);
  } catch (_) {
    stderr.writeln('Unexpected smoke test failure');
    exit(1);
  }
}
