import 'package:tunehub_core/tunehub_core.dart';

/// Shared catalog pagination policy, independent of UI and session state.
class CatalogLimits {
  static DetailOptions restore(Json? snapshot) {
    final limits = snapshot?['catalog_limits'] as Map? ?? {};
    return DetailOptions(
      trackLimit: limits['tracks'] as int? ?? 100,
      albumLimit: limits['albums'] as int? ?? 30,
      expandAlbums: limits['expand_albums'] as int? ?? 5,
    );
  }

  static DetailOptions expand(DetailOptions options) => DetailOptions(
    trackLimit: (options.trackLimit + 100).clamp(1, 500),
    albumLimit: (options.albumLimit + 30).clamp(1, 200),
    expandAlbums: (options.expandAlbums + 5).clamp(0, 100),
  );

  static bool canExpand({
    required MusicKind kind,
    required DetailOptions limits,
    required bool hasSnapshot,
    required bool hasEnabledProviders,
    required int Function() trackCount,
  }) {
    if (!hasSnapshot || !hasEnabledProviders) return false;
    if (kind == MusicKind.artist) {
      return limits.trackLimit < 500 || limits.albumLimit < 200;
    }
    return kind == MusicKind.album &&
        limits.trackLimit < 500 &&
        trackCount() >= limits.trackLimit;
  }
}
