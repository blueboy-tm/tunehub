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
  /// Stable, sanitized provider failures shared by desktop and mobile.
  static const providerCodes = {
    'bot_confirmation', 'age_restricted', 'authentication_required',
    'geo_restricted', 'rate_limited', 'private_video', 'members_only',
    'video_unavailable', 'tls_error', 'network_timeout', 'network_error',
    'no_formats', 'extractor_parse_error', 'access_denied',
    'service_unavailable', 'http_error', 'javascript_runtime_error',
  };

  /// Safe display text; never includes upstream exception text or URLs.
  /// Presentation can localize this by using [code].
  String get message => switch (code) {
    'bot_confirmation' => 'The source requires human verification. Open the original source to resolve it; automatic extraction cannot continue.',
    'authentication_required' => 'The source requires sign-in to access this media.',
    'age_restricted' => 'The source requires age verification.',
    'geo_restricted' => 'This media is not available in your region.',
    'rate_limited' => 'The source is limiting requests. Try again later.',
    'private_video' => 'This media is private.',
    'members_only' => 'This media is restricted to members.',
    'video_unavailable' => 'This media is unavailable or has been removed.',
    'tls_error' => 'The secure connection could not be verified.',
    'network_timeout' => 'The connection to the source timed out.',
    'network_error' => 'Could not connect to the source.',
    'no_formats' => 'No usable media formats were found.',
    'preview_only' => 'This source offers only a preview. Choose another available source for the full track.',
    'extractor_parse_error' => 'The extraction engine could not interpret the source response.',
    'access_denied' => 'The source denied access (HTTP 403).',
    'service_unavailable' => 'The source returned a server error (HTTP 5xx).',
    'http_error' => 'The source returned an HTTP error.',
    'javascript_runtime_error' => 'The JavaScript extraction engine failed.',
    'busy' => 'An extraction is already in progress.',
    'timeout' => 'The extraction exceeded its time limit.',
    'unsupported_source' => 'This source or link is not supported.',
    'provider_disabled' => 'This source is disabled.',
    'policy_changed' => 'Source settings changed during extraction.',
    'playlist_not_supported' => 'Playlist extraction is not supported.',
    'track_required' => 'Select an individual track.',
    'source_missing' => 'The selected track has no link for this source.',
    'cookies_not_supported' => 'Cookie files are not supported on this platform.',
    'cookie_file_missing' => 'The configured cookie file is missing.',
    'python_init_failed' => 'The embedded Python engine could not start.',
    'engine_start_failed' => 'The extraction engine could not start.',
    'version_mismatch' => 'The bundled extraction engine versions do not match.',
    'engine_initialization_failed' => 'Restart TuneHub to recover the extraction engine.',
    'output_limit' => 'The extraction result exceeded the size limit.',
    'invalid_json' => 'The extraction engine returned invalid data.',
    _ => 'The extraction engine failed for an unknown reason.',
  };

  @override
  String toString() => 'Media extraction failed ($code): $message';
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
