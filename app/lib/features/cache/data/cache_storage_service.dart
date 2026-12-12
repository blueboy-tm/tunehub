import 'dart:convert';

import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/cache/domain/cache_selection.dart';

/// Persistent cache maintenance; deliberately independent of Flutter,
/// session cancellation and presentation state.
class CacheStorageService {
  final LocalRepository repository;
  final IdentityCacheStore identityStore;

  const CacheStorageService(this.repository, this.identityStore);

  Future<Map<CacheCategory, CacheUsage>> usage({
    required int Function() searchEntries,
  }) async {
    await repository.settled;
    final counts = {for (final c in CacheCategory.values) c: CacheUsage()};
    counts[CacheCategory.search]!.entries = searchEntries();
    for (final row
        in (await (identityStore as ManagedCacheStore).entries()).values) {
      counts[CacheCategory.identity]!.add(row);
    }
    final records = await (repository.store as ManagedCacheStore).entries();
    for (final e in records.entries) {
      if (e.key.startsWith('v1:verified:')) {
        counts[CacheCategory.identity]!.add(e.value);
      }
      if (e.key.startsWith('v1:entity:')) {
        counts[CacheCategory.metadata]!.add(e.value);
      }
      if (!e.key.startsWith('v1:catalog:')) continue;
      if (e.value['snapshot'] != null) {
        counts[CacheCategory.catalog]!.add({
          'snapshot': e.value['snapshot'],
          'source_samples': e.value['source_samples'],
        });
      }
      for (final neg in (e.value['negative_until'] as Map? ?? {}).entries) {
        counts[CacheCategory.negative]!.add({neg.key: neg.value});
      }
    }
    return counts;
  }

  Future<void> clearDetails(CacheSelection selection, {
    required Duration freshness,
  }) async {
    final categories = selection.categories;
    final provider = selection.provider;
    if (categories.contains(CacheCategory.identity)) {
      await (identityStore as ManagedCacheStore).edit((entries) {
        entries.removeWhere((key, row) {
          final links = {
            for (final page in (row['pages'] as List? ?? []).whereType<Map>())
              if (page['root'] is Map)
                page['root']['platform']: page['root']['url'],
          };
          return selection.matches(links) &&
              selection.stale(row['saved_ms'], const Duration(hours: 24));
        });
      });
    }
    await repository.editCache((entries) {
      for (final key in entries.keys.toList()) {
        final row = entries[key]!;
        if (key.startsWith('v1:verified:') &&
            categories.contains(CacheCategory.identity) &&
            selection.matches(row['links'] as Map?) &&
            selection.stale(row['saved_ms'], const Duration(hours: 24))) {
          final reduced = remainingIdentity(row, provider);
          if (reduced == null) {
            entries.remove(key);
          } else {
            entries[key] = reduced;
          }
          continue;
        }
        if (key.startsWith('v1:entity:')) {
          if (categories.contains(CacheCategory.metadata) &&
              selection.matches(row['links'] as Map?) &&
              selection.stale(row['saved_ms'], freshness)) {
            if (provider != null && (row['links'] as Map).length > 1) {
              entries[key] = omitProvider(row, provider);
            } else {
              entries.remove(key);
            }
          }
          continue;
        }
        if (!key.startsWith('v1:catalog:')) continue;
        final snapshot = row['snapshot'] as Map?;
        final links =
            (snapshot?['item'] as Map?)?['links'] as Map? ??
            row['links'] as Map?;
        if (!selection.itemMatches(links)) continue;
        final negative = Map<String, dynamic>.from(
          row['negative_until'] as Map? ?? {},
        );
        if (categories.contains(CacheCategory.negative)) {
          negative.removeWhere(
            (key, value) => clearNegative(selection, key, value),
          );
          if (negative.length !=
              (row['negative_until'] as Map? ?? {}).length) {
            row['policy'] = null;
          }
          row['negative_until'] = negative;
        }
        if (row['snapshot'] == null && negative.isEmpty) {
          entries.remove(key);
          continue;
        }
        if (!selection.matches(links)) continue;
        if (categories.any(
          {
            CacheCategory.catalog,
            CacheCategory.identity,
            CacheCategory.metadata,
          }.contains,
        )) {
          (row['source_samples'] as Map?)?.removeWhere(
            (_, sample) =>
                (provider == null ||
                    sample['root']['platform'] == provider) &&
                selection.stale(sample['saved_ms'], freshness),
          );
        }
        if (categories.contains(CacheCategory.catalog) &&
            selection.stale(row['saved_ms'], freshness)) {
          if (provider != null &&
              (links?.length ?? 0) > 1 &&
              snapshot != null) {
            final projected = omitProvider(snapshot, provider);
            entries[key] = {
              ...row,
              'snapshot': projected,
              'negative_until': negative,
              if (row['selection'] is Map)
                'selection': omitProvider(row['selection'] as Map, provider),
              'policy': (row['policy'] as String?)
                  ?.split(',')
                  .where((p) => p != provider)
                  .join(','),
            };
          } else if (negative.isEmpty) {
            entries.remove(key);
          } else {
            entries[key] = {'negative_until': negative, 'links': links};
          }
        } else if (!selection.expiredOnly &&
            (categories.contains(CacheCategory.identity) ||
                categories.contains(CacheCategory.metadata))) {
          row['policy'] = null;
          if (snapshot != null &&
              categories.contains(CacheCategory.metadata)) {
            if (provider == null) {
              snapshot.remove('sources');
              snapshot.remove('fields');
            } else {
              for (final field in ['sources', 'fields']) {
                final values = snapshot[field];
                if (values is Map) {
                  snapshot[field] = omitProvider(values, provider);
                }
              }
            }
          }
          if (snapshot != null &&
              categories.contains(CacheCategory.identity)) {
            final entity =
                entries[key.replaceFirst('v1:catalog:', 'v1:entity:')];
            snapshot['item'] = row['selection'] ?? entity ?? snapshot['item'];
            snapshot.remove('identity');
          }
        }
      }
    });
  }
}

Json? remainingIdentity(Json row, String? provider) {
  if (provider == null) return null;
  final reduced = omitProvider(row, provider);
  final links = reduced['links'] as Map;
  final sources = reduced['source_rows'] as Map;
  final removed = (row['links'] as Map)[provider];
  sources.removeWhere((_, source) => source['platform'] == provider);
  if (row['kind'] == MusicKind.track.name && removed != null) {
    for (final source in sources.entries.toList()) {
      if (source.value['shared_with'] != removed) continue;
      links.remove(source.value['platform']);
      sources.remove(source.key);
    }
  }
  return links.length < 2 ? null : reduced;
}

bool clearNegative(CacheSelection selection, String key, Object? until) {
  if (selection.expiredOnly &&
      until is int &&
      until > DateTime.now().millisecondsSinceEpoch) {
    return false;
  }
  if (selection.provider == null) return true;
  try {
    final decoded = jsonDecode(key);
    return decoded is List && decoded.lastOrNull == selection.provider;
  } on FormatException {
    return key == selection.provider;
  }
}
