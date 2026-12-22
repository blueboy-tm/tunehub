import 'dart:convert';
import 'dart:io';

import 'media_cookie.dart';

enum MediaFormatKind { audio, video, combined, unknown }

/// Ephemeral playback information. Never persist or log this object: its URLs
/// and raw metadata can contain signed credentials.
class ExtractedMedia {
  final Map<String, dynamic> raw;
  final List<MediaFormat> formats;
  final DateTime extractedAt;
  final String? cookieFile;
  final List<String> warnings;

  ExtractedMedia.fromJson(
    Map<String, dynamic> json, {
    required this.extractedAt,
    this.cookieFile,
    List<String> warnings = const [],
  }) : raw = Map.unmodifiable(json),
       warnings = List.unmodifiable(warnings),
       formats = List.unmodifiable(_formats(json));

  ExtractedMedia.localAudio(File file, {required String extension})
      : raw = const {}, warnings = const [], cookieFile = null,
        extractedAt = DateTime.now().toUtc(),
        formats = List.unmodifiable([MediaFormat.localAudio(file, extension)]);

  ExtractedMedia.localFormats(Iterable<MediaFormat> local)
      : raw = const {}, warnings = const [], cookieFile = null,
        extractedAt = DateTime.now().toUtc(),
        formats = List.unmodifiable(local.where((f) => f.appOwnedFile != null));

  String? get title => raw['title'] as String?;
  String? get id => raw['id'] as String?;
  bool get previewOnly => formats.isNotEmpty && formats.every((f) => f.isPreview);

  static Iterable<MediaFormat> _formats(Map<String, dynamic> json) sync* {
    final rows = json['formats'];
    if (rows is! List) return;
    for (final row in rows.whereType<Map>()) {
      final format = Map<String, dynamic>.from(row);
      final uri = Uri.tryParse(format['url']?.toString() ?? '');
      if (uri == null ||
          !['http', 'https'].contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          format['protocol'] == 'mhtml' ||
          (format['vcodec'] == 'none' && format['acodec'] == 'none')) {
        continue;
      }
      // yt-dlp can copy its selected format into the top-level result.
      final selected = Uri.tryParse(json['url']?.toString() ?? '');
      final sharesContext =
          selected == null ||
          !selected.hasAuthority ||
          sameMediaOrigin(selected, uri);
      yield MediaFormat._(
        format,
        uri,
        sharesContext ? json['http_headers'] : null,
        selected != null && selected.hasAuthority && sharesContext
            ? json['cookies']
            : null,
      );
    }
  }
}

class MediaFormat {
  final Map<String, dynamic> raw;
  final Uri url;
  final File? appOwnedFile;

  /// Validated extractor headers for the format's own origin.
  final Map<String, String> httpHeaders;
  final List<MediaCookie> cookies;
  final DateTime? expiresAt;

  MediaFormat._(
    Map<String, dynamic> json,
    this.url,
    Object? commonHeaders,
    Object? commonCookies,
  ) : appOwnedFile = null, raw = Map.unmodifiable(json),
      httpHeaders = Map.unmodifiable(
        _headers(commonHeaders, json['http_headers']),
      ),
      cookies = List.unmodifiable(
        {
          for (final cookie in [
            ...MediaCookie.fromYtDlp(commonCookies, url),
            ...MediaCookie.fromYtDlp(json['cookies'], url),
          ])
            cookie.key: cookie,
        }.values,
      ),
      expiresAt = mediaUrlExpiry(url);

  // Extractor JSON cannot construct this format.
  MediaFormat.localAudio(File file, String extension, {num? bitrate, String? reference, int? durationMs})
      : appOwnedFile = file, url = file.uri, expiresAt = null,
        httpHeaders = const {}, cookies = const [],
        raw = Map.unmodifiable({
          'format_id': 'local-audio', 'protocol': 'file', 'ext': extension,
          'acodec': extension, 'vcodec': 'none', 'abr': ?bitrate,
          'local_reference': ?reference, 'duration_ms': ?durationMs,
        });

  MediaFormat.localVideo(File file, String extension, int? height, {String? reference, bool hasAudio = true, int? durationMs})
      : appOwnedFile = file, url = file.uri, expiresAt = null,
        httpHeaders = const {}, cookies = const [],
        raw = Map.unmodifiable({
          'format_id': 'local-video', 'protocol': 'file', 'ext': extension,
          'acodec': hasAudio ? 'unknown' : 'none', 'vcodec': 'unknown', 'height': ?height,
          'local_reference': ?reference, 'duration_ms': ?durationMs,
        });

  String get id => raw['format_id']?.toString() ?? '';
  String? get protocol => raw['protocol'] as String?;
  String? get extension => raw['ext'] as String?;
  String? get resolution => raw['resolution'] as String?;
  num? get audioBitrate => raw['abr'] as num?;
  num? get bitrate => raw['tbr'] as num?;
  num? get fps => raw['fps'] as num?;
  num? get fileSize => (raw['filesize'] ?? raw['filesize_approx']) as num?;
  bool get isHls => protocol?.startsWith('m3u8') == true || url.path.endsWith('.m3u8');
  bool get hasDrm => raw['has_drm'] == true;

  /// yt-dlp marks SoundCloud snippets with a preview format ID suffix.
  /// Never infer a preview solely from a short track duration.
  bool get isPreview => RegExp(r'(^|[_-])preview($|[_-])', caseSensitive: false)
      .hasMatch(id) || raw['snipped'] == true;

  MediaFormatKind get kind {
    final v = raw['vcodec'];
    final a = raw['acodec'];
    if (v == 'none' && a != 'none' && (a != null || resolution == 'audio only')) {
      return MediaFormatKind.audio;
    }
    if (v != null && v != 'none' && a == 'none') return MediaFormatKind.video;
    if (v != null && v != 'none' && a != null && a != 'none') return MediaFormatKind.combined;
    return MediaFormatKind.unknown;
  }

  bool needsRefresh(DateTime now, {Duration margin = const Duration(seconds: 30)}) =>
      expiresAt != null && !expiresAt!.isAfter(now.toUtc().add(margin));

  static Map<String, String> _headers(Object? common, Object? specific) {
    const allowed = {
      'user-agent',
      'accept',
      'accept-language',
      'referer',
      'origin',
      'sec-fetch-mode',
      'sec-fetch-site',
      'sec-fetch-dest',
      'sec-fetch-user',
    };
    final result = <String, String>{};
    for (final input in [common, specific]) {
      if (input is! Map) continue;
      for (final entry in input.entries) {
        final key = entry.key.toString().toLowerCase();
        final value = entry.value;
        if (allowed.contains(key) &&
            value is String &&
            !RegExp(r'[^\x20-\x7e\x80-\xff]').hasMatch(value)) {
          result[key] = value;
        }
      }
    }
    return result;
  }
}

/// Best-effort expiry hint, not signature validation or proof of availability.
/// Recognizes common query parameters, YouTube path expiry and CloudFront
/// custom policy. The earliest recognized timestamp wins.
DateTime? mediaUrlExpiry(Uri uri) {
  final candidates = <int>[];
  void add(Object? value) {
    final epoch = int.tryParse(value?.toString() ?? '');
    if (epoch != null && epoch > 0 && epoch < 253402300800) candidates.add(epoch);
  }
  for (final key in ['expire', 'expires', 'Expires']) {
    for (final value in uri.queryParametersAll[key] ?? const <String>[]) { add(value); }
  }
  final segments = uri.pathSegments;
  for (var i = 0; i + 1 < segments.length; i++) {
    if (segments[i] == 'expire') add(segments[i + 1]);
  }
  for (final policy in uri.queryParametersAll['Policy'] ?? const <String>[]) {
    if (policy.length > 16384) continue;
    try {
      // CloudFront substitutes -, _, ~ for +, =, / respectively.
      final encoded = policy.replaceAll('-', '+').replaceAll('_', '=').replaceAll('~', '/');
      final doc = jsonDecode(utf8.decode(base64.decode(base64.normalize(encoded))));
      if (doc is! Map || doc['Statement'] is! List) continue;
      for (final statement in (doc['Statement'] as List).whereType<Map>()) {
        final condition = statement['Condition'];
        if (condition is! Map) continue;
        final limit = condition['DateLessThan'];
        if (limit is Map) add(limit['AWS:EpochTime']);
      }
    } on FormatException {
      // Ignore malformed/unrecognized expiry hints.
    }
  }
  if (candidates.isEmpty) return null;
  candidates.sort();
  return DateTime.fromMillisecondsSinceEpoch(candidates.first * 1000, isUtc: true);
}
