part of 'discovery.dart';

class CacheSelection {
  final Set<CacheCategory> categories;
  final String? provider;
  final MusicItem? item;
  final bool expiredOnly;
  const CacheSelection(
    this.categories, {
    this.provider,
    this.item,
    this.expiredOnly = false,
  });

  bool _itemMatches(Map? links) =>
      item == null ||
      item!.links.values.any((url) => links?.containsValue(url) == true);

  bool matches(Map? links) =>
      _itemMatches(links) &&
      (provider == null || links?.containsKey(provider) == true);

  bool stale(Object? timestamp, Duration ttl) =>
      !expiredOnly ||
      timestamp is int &&
          DateTime.now().millisecondsSinceEpoch - timestamp >=
              ttl.inMilliseconds;
}

/// A cached display envelope can contain several independent providers. Keep
/// the remaining projections when clearing just one catalog.
Json _omitProvider(Map source, String provider) {
  dynamic project(dynamic value) {
    if (value is List) {
      return [
        for (final child in value)
          if (child != provider &&
              !(child is Map && child['platform'] == provider) &&
              !(child is Map &&
                  child['links'] is Map &&
                  (child['links'] as Map).keys.every((p) => p == provider)))
            project(child),
      ];
    }
    if (value is Map) {
      return {
        for (final e in value.entries)
          if (e.key != provider && !e.key.toString().startsWith('$provider:'))
            e.key.toString(): project(e.value),
      };
    }
    return value;
  }

  return Json.from(project(source) as Map);
}

extension DiscoveryCacheControl on Discovery {
  Future<Map<CacheCategory, CacheUsage>> cacheUsage() async {
    await repository.settled;
    final counts = {for (final c in CacheCategory.values) c: CacheUsage()};
    counts[CacheCategory.search]!.entries = _engine.searchCacheEntries;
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
    final images = PaintingBinding.instance.imageCache;
    counts[CacheCategory.decodedArtwork]!
      ..bytes = images.currentSizeBytes
      ..entries = images.currentSize;
    return counts;
  }

  Future<void> clearCached(CacheSelection selection) {
    final previous = _maintenance;
    final task = previous == null
        ? _clearCached(selection)
        : previous.then((_) => _clearCached(selection));
    _maintenance = task;
    return task.whenComplete(() {
      if (identical(_maintenance, task)) _maintenance = null;
    });
  }

  Future<void> _clearCached(CacheSelection selection) async {
    final categories = selection.categories;
    final target = selection.item;
    if (categories.contains(CacheCategory.identity)) {
      _identityEpoch++;
      _viewRevision++;
    }
    final provider = selection.provider;
    // Capture all known source and bounded CDN URLs before metadata removal.
    // Disabled-provider files are still eligible for an explicit cache clear.
    final artworkUrls = target == null ? null : {
      for (final list in (target.source['artwork'] as Map? ?? {})
          .values.whereType<List>())
        for (final image in rowArtworkVariants(artworkList(list)))
          if (image['url'] is String) image['url'] as String,
      for (final link in target.links.entries)
        for (final image in rowArtworkVariants(
          _directArtwork[(target.kind, link.key, link.value)]?.$2 ?? [],
        ))
          if (image['url'] is String) image['url'] as String,
    };
    if (categories.any({CacheCategory.catalog, CacheCategory.identity,
        CacheCategory.metadata}.contains)) {
      _directArtwork.removeWhere((key, value) =>
          (target == null || (target.kind == key.$1 &&
              target.links.containsValue(key.$3))) &&
          (provider == null || provider == key.$2) &&
          selection.stale(value.$1, DetailEntry.freshness));
      _viewRevision++;
    }
    Json? remainingIdentity(Json row) {
      if (provider == null) return null;
      final reduced = _omitProvider(row, provider);
      if ((reduced['links'] as Map).length < 2) return null;
      (reduced['source_rows'] as Map).removeWhere(
        (_, v) => v['platform'] == provider,
      );
      return reduced;
    }

    if (categories.contains(CacheCategory.identity)) {
      for (final e in _verified.entries.toList()) {
        if (!selection.matches(e.value['links'] as Map?) ||
            !selection.stale(e.value['saved_ms'], const Duration(hours: 24))) {
          continue;
        }
        _verified.remove(e.key);
        _identityKeys.removeWhere((_, v) => v == e.key);
        final reduced = remainingIdentity(e.value);
        if (reduced != null) _restoreVerified(e.key, reduced);
      }
    }
    if (categories.contains(CacheCategory.identity) ||
        categories.contains(CacheCategory.search)) {
      _evidenceAttempts.clear();
      _proofSamples.removeWhere(
        (url, p) =>
            (target == null || target.links.containsValue(url)) &&
            (provider == null || p.$2.root.platform == provider) &&
            selection.stale(
              p.$1.millisecondsSinceEpoch,
              const Duration(minutes: 5),
            ),
      );
      if (enrichment != null && !searching) _searchToken?.cancel();
    }
    if (categories.contains(CacheCategory.search)) {
      if (!selection.expiredOnly &&
          (target == null ||
              searching ||
              query.toLowerCase() == target.name.toLowerCase() ||
              searchRows.any((row) => selection.matches(row.links)))) {
        _timer?.cancel();
        _searchToken?.cancel();
        _queryGeneration++;
        search = null;
        searchRows = const [];
        searching = false;
      }
      _engine.invalidateSearch(
        provider: provider,
        entityUrls: target?.links.values.toSet(),
        query: target?.name,
        expiredOnly: selection.expiredOnly,
      );
    }
    final detailCategories = categories.difference({
      CacheCategory.search,
      CacheCategory.artwork,
      CacheCategory.decodedArtwork,
    });
    if (detailCategories.isNotEmpty) {
      for (final entry in _entries.values) {
        if (!selection._itemMatches(entry.item.links) ||
            provider != null &&
                !entry.item.links.containsKey(provider) &&
                entry._pending == null &&
                !(categories.contains(CacheCategory.negative) &&
                    entry._negativeUntil.keys.any(
                      (key) => _clearNegative(selection, key, 0),
                    ))) {
          continue;
        }
        if (selection.expiredOnly &&
            !entry.isStale &&
            !entry._negativeUntil.entries.any(
              (e) => _clearNegative(selection, e.key, e.value),
            )) {
          continue;
        }
        entry.invalidate();
        if (categories.any(
          {
            CacheCategory.catalog,
            CacheCategory.identity,
            CacheCategory.metadata,
          }.contains,
        )) {
          entry._savedSamples.removeWhere(
            (_, row) => provider == null || row['root']['platform'] == provider,
          );
        }
        if (categories.contains(CacheCategory.negative)) {
          entry._evidenceBackoff.clear();
          entry._negativeUntil.removeWhere(
            (key, until) => _clearNegative(selection, key, until),
          );
        }
        if (categories.contains(CacheCategory.catalog) &&
            selection.stale(
              entry._saved?.millisecondsSinceEpoch,
              DetailEntry.freshness,
            )) {
          if (provider != null &&
              entry.item.links.keys.any((p) => p != provider) &&
              entry.snapshot != null) {
            entry.snapshot = _omitProvider(entry.snapshot!, provider);
          } else {
            entry.snapshot = null;
            entry._saved = null;
          }
          entry._signature = null;
        }
        if (!selection.expiredOnly &&
            (categories.contains(CacheCategory.identity) ||
                categories.contains(CacheCategory.metadata))) {
          final view = entry.snapshot == null
              ? null
              : Json.from(entry.snapshot!);
          if (categories.contains(CacheCategory.identity)) {
            entry.item = provider == null
                ? entry.seed
                : MusicItem.fromRow(entry.seed.kind, {
                    ...entry.item.toJson(),
                    'links': {...entry.item.links}
                      ..remove(provider)
                      ..addAll(entry.seed.links),
                  });
            view?.remove('identity');
            if (view != null) view['item'] = entry.item.toJson();
          }
          if (categories.contains(CacheCategory.metadata) && view != null) {
            for (final field in ['sources', 'fields']) {
              if (provider == null) {
                view.remove(field);
              } else if (view[field] is Map) {
                view[field] = _omitProvider(view[field] as Map, provider);
              }
            }
          }
          entry.snapshot = view;
          entry._signature = null;
        }
        if (categories.contains(CacheCategory.negative)) {
          entry._signature = null;
        }
        entry.notifyCacheChange();
      }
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
            final reduced = remainingIdentity(row);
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
                selection.stale(row['saved_ms'], DetailEntry.freshness)) {
              if (provider != null && (row['links'] as Map).length > 1) {
                entries[key] = _omitProvider(row, provider);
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
          if (!selection._itemMatches(links)) continue;
          final negative = Map<String, dynamic>.from(
            row['negative_until'] as Map? ?? {},
          );
          if (categories.contains(CacheCategory.negative)) {
            negative.removeWhere(
              (key, value) => _clearNegative(selection, key, value),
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
                  selection.stale(sample['saved_ms'], DetailEntry.freshness),
            );
          }
          if (categories.contains(CacheCategory.catalog) &&
              selection.stale(row['saved_ms'], DetailEntry.freshness)) {
            if (provider != null &&
                (links?.length ?? 0) > 1 &&
                snapshot != null) {
              final projected = _omitProvider(snapshot, provider);
              entries[key] = {
                ...row,
                'snapshot': projected,
                'negative_until': negative,
                if (row['selection'] is Map)
                  'selection': _omitProvider(row['selection'] as Map, provider),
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
                    snapshot[field] = _omitProvider(values, provider);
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
    if (categories.contains(CacheCategory.artwork) ||
        categories.contains(CacheCategory.decodedArtwork)) {
      await artwork.clear(
        files: categories.contains(CacheCategory.artwork),
        decoded: categories.contains(CacheCategory.decodedArtwork),
        provider: provider,
        expiredOnly: selection.expiredOnly,
        urls: artworkUrls,
      );
    }
    if (categories.contains(CacheCategory.identity) && search != null) {
      searchRows = [];
      _publishSearch(search!, register: false);
    }
    record('cache_cleared', {
      'categories': categories.map((c) => c.name).toList(),
      'provider': ?provider,
      'item': ?target?.name,
      'expired_only': selection.expiredOnly,
    });
    _cacheChanged();
  }
}

bool _clearNegative(CacheSelection selection, String key, Object? until) {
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
