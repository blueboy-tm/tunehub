import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../artwork/application/artwork_access.dart';
import '../domain/playback_backend.dart';

typedef ResolveBackgroundArtwork =
    Future<Uri?> Function(PlaybackRequest request, bool Function() current);

/// Same identity and provider-policy rules as the visible track artwork.
/// Use the existing validated cache instead of giving the OS a remote URL.
Future<Uri?> loadBackgroundArtwork(
  ArtworkAccess access,
  PlaybackRequest request,
  bool Function() current,
) async {
  final cache = access.artwork;
  bool allowed(String provider) =>
      current() && !cache.clearing && access.artworkAllowed(provider);
  if (!current() || cache.clearing) return null;
  cache.applyPolicy(access.artworkAllowed);
  final candidates = [
    ...selectArtwork(
      request.item, access.priority, access.enabled, 512,
      ArtworkContext.detail,
    ),
    ...selectArtwork(
      request.item, access.priority, access.enabled, 512,
      ArtworkContext.thumbnail,
      measuredDimensions: cache.dimensions,
    ),
  ];
  final seen = <(String, String)>{};
  for (final image in candidates) {
    if (!current() || cache.clearing) return null;
    final provider = image['provider'] as String;
    final url = image['url'] as String;
    if (!allowed(provider) || !seen.add((provider, url))) continue;
    if (seen.length > 4) break;
    try {
      await for (final event in cache.getImageFile(
        url,
        key: 'art/$provider/$url',
        headers: {'X-Local-Artwork-Provider': provider},
      ).timeout(const Duration(seconds: 15))) {
        if (!allowed(provider)) break;
        if (event is FileInfo &&
            await event.file.exists() &&
            await event.file.length() <= 8 * 1024 * 1024 &&
            allowed(provider)) {
          return Uri.file(event.file.path);
        }
      }
    } catch (_) {
      // Try the next eligible artwork. Audio playback is independent.
    }
  }
  return null;
}
