import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/app/dependencies.dart';

import '../data/desktop_ytdlp_backend.dart';
import 'media_extractor.dart';

/// Lazy bundled desktop runtime. Unsupported targets fail closed until their
/// platform backend is implemented. No work begins at provider construction.
final extractionBackendProvider = Provider<ExtractionBackend>((ref) {
  return DesktopYtDlpBackend();
});

final mediaExtractorProvider = Provider<MediaExtractor>((ref) {
  final session = ref.watch(discoveryProvider);
  return MediaExtractor(
    backend: ref.watch(extractionBackendProvider),
    providerEnabled: (provider) => session.enabled.contains(provider),
    policyGeneration: () => session.policyGeneration,
  );
});
