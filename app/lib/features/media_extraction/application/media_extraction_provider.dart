import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/app/dependencies.dart';

import '../../../core/diagnostics/debug_diagnostics.dart';
import '../data/android_ytdlp_backend.dart';
import '../data/desktop_ytdlp_backend.dart';
import '../data/ios_ytdlp_backend.dart';
import 'engine_update_providers.dart';
import 'media_extractor.dart';

/// Lazy platform selection. No work begins at provider construction.
final extractionBackendProvider = Provider<ExtractionBackend>((ref) {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    return IosYtDlpBackend();
  }
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    return AndroidYtDlpBackend();
  }
  return DesktopYtDlpBackend(
    runtimeStore: ref.watch(desktopRuntimeStoreProvider),
    diagnostic: kDebugMode
        ? (exitCode, categories) => debugDiagnostic(
            'extraction.yt_dlp',
            () => 'exit_code=$exitCode categories=[${categories.join(', ')}]',
          )
        : null,
  );
});

final mediaExtractorProvider = Provider<MediaExtractor>((ref) {
  final session = ref.watch(discoveryProvider);
  return MediaExtractor(
    backend: ref.watch(extractionBackendProvider),
    providerEnabled: (provider) => session.enabled.contains(provider),
    policyGeneration: () => session.policyGeneration,
  );
});
