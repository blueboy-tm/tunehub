import 'package:tunehub_core/tunehub_core.dart';

import '../domain/extracted_media.dart';

/// A narrow platform boundary. Mobile embeddings can implement this without
/// changing discovery, source selection or playback models.
abstract interface class ExtractionBackend {
  Future<ExtractionPayload> extract(Uri url, {String? cookieFile});
}

class ExtractionPayload {
  final Map<String, dynamic> json;
  final List<String> warnings;
  const ExtractionPayload(this.json, {this.warnings = const []});
}

class ExtractionException implements Exception {
  final String code;
  const ExtractionException(this.code);
  @override
  String toString() => 'Media extraction failed ($code)';
}

class MediaExtractor {
  final ExtractionBackend backend;
  final bool Function(String) providerEnabled;
  final int Function() policyGeneration;
  /// Supplied by trusted app code; paths must be provider-specific, private
  /// and outside disposable cache directories. No browser-cookie import.
  final String? Function(String)? cookieFileFor;
  bool _busy = false;

  MediaExtractor({required this.backend, required this.providerEnabled,
    required this.policyGeneration, this.cookieFileFor});

  Future<ExtractedMedia> extractItem(MusicItem item, String provider) {
    if (item.kind != MusicKind.track) throw const ExtractionException('track_required');
    final link = item.links[provider];
    if (link == null) throw const ExtractionException('source_missing');
    return extractUrl(link, provider: provider);
  }

  /// Explicit source only; never infer an equivalent recording from a name.
  Future<ExtractedMedia> extractUrl(String link, {required String provider}) async {
    if (!providerEnabled(provider)) throw const ExtractionException('provider_disabled');
    final uri = Uri.tryParse(link);
    if (uri == null || !isSupportedSource(uri, provider)) {
      throw const ExtractionException('unsupported_source');
    }
    if (_busy) throw const ExtractionException('busy');
    _busy = true;
    final generation = policyGeneration();
    try {
      final cookieFile = cookieFileFor?.call(provider);
      final payload = await backend.extract(uri, cookieFile: cookieFile);
      if (generation != policyGeneration() || !providerEnabled(provider)) {
        throw const ExtractionException('policy_changed');
      }
      if (payload.json['entries'] != null) throw const ExtractionException('playlist_not_supported');
      final result = ExtractedMedia.fromJson(payload.json,
          extractedAt: DateTime.now().toUtc(), cookieFile: cookieFile, warnings: payload.warnings);
      if (result.formats.isEmpty) throw const ExtractionException('no_formats');
      return result;
    } finally {
      _busy = false;
    }
  }
}

bool isSupportedSource(Uri url, String provider) {
  if (url.scheme != 'https' || url.userInfo.isNotEmpty || url.port != 443) return false;
  final host = url.host.toLowerCase();
  return switch (provider) {
    'YM' => host == 'music.youtube.com',
    'Y' => const {'youtube.com', 'www.youtube.com', 'm.youtube.com', 'youtu.be'}.contains(host),
    'SC' => const {'soundcloud.com', 'www.soundcloud.com', 'm.soundcloud.com', 'on.soundcloud.com'}.contains(host),
    _ => false, // Spotify remains a metadata source; no full-stream extraction.
  };
}
