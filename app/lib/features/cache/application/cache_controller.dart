import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/cache/domain/cache_selection.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';

typedef CacheInspection = ({
  Map<CacheCategory, CacheUsage> usage,
  int? fileBytes,
});

typedef CacheLimits = ({int search, int artworkMiB});

/// The cache page owns its temporary selection, not storage coordination.
/// All storage operations go through this application boundary.
class CacheController {
  final Discovery _session;
  const CacheController(this._session);

  Future<CacheInspection> inspect() async {
    final counts = await _session.cacheUsage();
    final bytes = await _session.repository.cacheFileBytes(_session.identityStore);
    final (files, size) = await _session.artwork.usage();
    counts[CacheCategory.artwork]!
      ..entries = files
      ..bytes = size;
    return (usage: Map.unmodifiable(counts), fileBytes: bytes);
  }

  Future<void> clear(CacheSelection selection) => _session.clearCached(selection);

  void setSearchLimit(int entries) => _session.setSearchLimit(entries);
  void setArtworkLimit(int size) => _session.setArtworkLimit(size);
}

final cacheControllerProvider = Provider<CacheController>(
  (ref) => CacheController(ref.watch(discoveryProvider)),
);

final cacheLimitsProvider = NotifierProvider<CacheLimitsController, CacheLimits>(
  CacheLimitsController.new,
);

class CacheLimitsController extends Notifier<CacheLimits> {
  @override
  CacheLimits build() {
    final session = ref.watch(discoveryProvider);
    CacheLimits snapshot() =>
        (search: session.searchLimit, artworkMiB: session.artworkLimitMiB);
    void changed() {
      final next = snapshot();
      if (state != next) state = next;
    }
    session.addListener(changed);
    ref.onDispose(() => session.removeListener(changed));
    return snapshot();
  }
}
