import '../../application/catalog.dart';
import '../../application/identity.dart';
import 'identity_cache.dart';
import '../../domain/model.dart';

/// Display data restored from disk. Fetch a resolved catalog to revalidate
/// current provider coverage and obtain fresh in-process continuations.
class CachedCatalogSnapshot {
  final DateTime savedAt;
  final bool isStale;
  final Map<String, List<MusicItem>> _rows;
  final Map<String, String> providerStatuses;

  CachedCatalogSnapshot._(
    this.savedAt,
    this.isStale,
    this._rows,
    this.providerStatuses,
  );

  List<MusicItem> items(MusicKind kind) => _rows[kind.plural] ?? const [];
}

/// Optional cache for rendering the last complete catalog during refresh.
/// Use an application-owned store dedicated to catalog snapshots.
class CatalogSnapshotCache {
  final IdentityCacheStore store;
  final Duration freshness;
  final Duration retention;

  CatalogSnapshotCache(
    this.store, {
    this.freshness = const Duration(minutes: 15),
    this.retention = const Duration(days: 1),
  }) {
    if (freshness <= Duration.zero || retention < freshness) {
      throw ArgumentError('Invalid catalog cache lifetimes');
    }
  }

  String _key(ResolvedIdentity identity, DetailOptions options) {
    final pages =
        identity.pages
            .map((page) => Uri.encodeComponent(page.root.url))
            .toList()
          ..sort();
    return 'catalog:1:${identity.selected.kind.name}:${options.key}:${pages.join(',')}';
  }

  /// Saves public display rows and provider status. Raw responses, selected
  /// source data, continuation tokens, and account headers stay out of storage.
  Future<void> write(ResolvedCatalog catalog) async {
    if (catalog.stage != 'complete' || catalog.identity.pages.isEmpty) return;
    await store.write(_key(catalog.identity, catalog.options), {
      'schema': 1,
      'saved_ms': DateTime.now().millisecondsSinceEpoch,
      'statuses': {
        for (final entry in catalog.providers.entries)
          entry.key: entry.value['status'],
      },
      'rows': {
        for (final kind in MusicKind.values)
          kind.plural: [
            for (final row in catalog.results[kind.plural] ?? const <Json>[])
              {
                for (final field in [
                  'name',
                  'artists',
                  'links',
                  'alternatives',
                  'link_provenance',
                  'match_status',
                  'recordings',
                  'conflicting_isrc',
                ])
                  if (row.containsKey(field)) field: row[field],
              },
          ],
      },
    });
  }

  Future<CachedCatalogSnapshot?> read(
    ResolvedIdentity identity, {
    DetailOptions options = const DetailOptions(),
  }) async {
    if (identity.pages.isEmpty) return null;
    try {
      final record = await store.read(_key(identity, options));
      if (record == null || record['schema'] != 1) return null;
      final saved = DateTime.fromMillisecondsSinceEpoch(
        record['saved_ms'] as int,
      );
      final age = DateTime.now().difference(saved);
      if (age.isNegative || age >= retention) return null;
      final rows = record['rows'] as Map;
      return CachedCatalogSnapshot._(saved, age >= freshness, {
        for (final kind in MusicKind.values)
          kind.plural: List.unmodifiable(
            (rows[kind.plural] as List).map(
              (row) => MusicItem.fromRow(
                kind,
                Map<String, dynamic>.from(row as Map),
              ),
            ),
          ),
      }, Map.unmodifiable(Map<String, String>.from(record['statuses'] as Map)));
    } catch (_) {
      return null;
    }
  }

  Future<void> clear() => store.clear();
}
