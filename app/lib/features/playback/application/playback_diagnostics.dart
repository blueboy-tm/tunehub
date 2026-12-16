import 'package:flutter/foundation.dart';

import '../../../core/diagnostics/debug_diagnostics.dart';
import '../../media_extraction/domain/extracted_media.dart';

String playbackProviderLabel(String provider) => switch (provider) {
  'YM' || 'Y' || 'SC' => provider,
  _ => 'unknown',
};

// yt-dlp metadata is provider-controlled. Keep known format conventions and
// omit arbitrary strings, which can contain identifiers or credentials.
final _formatId = RegExp(
  r'^(?:[0-9]{1,5}(?:-(?:[0-9]{1,3}|drc))?|(?:hls|http|https)_(?:mp3|opus|aac)(?:_[0-9]{1,4}){0,3}|download)$',
);
final _codec = RegExp(
  r'^(?:none|opus|vorbis|aac|mp3|flac|alac|ac3|eac3|mp4a(?:\.[0-9a-f]{1,6}){0,2}|(?:avc1|av01|vp8|vp9|vp09|hev1|hvc1)(?:\.[0-9a-fmh]{1,8}){0,9})$',
  caseSensitive: false,
);

void logPlaybackFormat(String stage, MediaFormat format, DateTime now) {
  if (!kDebugMode) return;
  final id = format.raw['format_id'];
  final protocol = format.raw['protocol'];
  final extension = format.raw['ext'];
  final container = format.raw['container'] ?? extension;
  final resolution = format.raw['resolution'];
  final expiry = format.expiresAt;
  final expiryStatus = switch (expiry) {
    null => 'unknown',
    _ when !expiry.isAfter(now) => 'expired',
    _ when format.needsRefresh(now) => 'expiring',
    _ => 'fresh',
  };
  String field(Object? value, RegExp allowed) =>
      value is String && allowed.matchAsPrefix(value)?.end == value.length
      ? value
      : 'unknown';
  Object bitrate(Object? value) =>
      value is num && value.isFinite ? value : 'unknown';

  debugDiagnostic(
    stage,
    () =>
        'format_id=${field(id is int ? id.toString() : id, _formatId)} '
        'protocol=${const {'http', 'https', 'm3u8', 'm3u8_native', 'http_dash_segments'}.contains(protocol) ? protocol : 'unknown'} '
        'container=${const {'mp3', 'mp4', 'mp4_dash', 'm4a', 'm4a_dash', 'webm', 'webm_dash', 'ogg', 'opus', 'aac', 'ts', 'mpegts', 'flac', 'mkv', 'mov', 'wav'}.contains(container) ? container : 'unknown'} '
        'acodec=${field(format.raw['acodec'], _codec)} '
        'vcodec=${field(format.raw['vcodec'], _codec)} '
        'abr_kbps=${bitrate(format.raw['abr'])} tbr_kbps=${bitrate(format.raw['tbr'])} '
        'kind=${resolution == null || resolution is String ? format.kind.name : 'unknown'} '
        'preview=${format.isPreview} '
        'expiry=$expiryStatus drm=${format.raw['has_drm'] != null && format.raw['has_drm'] != false} '
        'headers=[${format.httpHeaders.keys.join(', ')}] cookies=${format.cookies.length}',
  );
}
