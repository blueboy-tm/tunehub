part of 'discovery.dart';

extension DiscoveryCacheControl on Discovery {
  Future<Map<CacheCategory, CacheUsage>> cacheUsage() async {
    final counts = await _cacheStorage.usage(
      searchEntries: () => _engine.searchCacheEntries,
    );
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
      _canonical.invalidateProjection();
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
          _canonical.artworkFor(target.kind, link.key, link.value),
        ))
          if (image['url'] is String) image['url'] as String,
    };
    if (categories.any({CacheCategory.catalog, CacheCategory.identity,
        CacheCategory.metadata}.contains)) {
      _canonical.clearArtworkWhere((key, value) =>
          (target == null || (target.kind == key.$1 &&
              target.links.containsValue(key.$3))) &&
          (provider == null || provider == key.$2) &&
          selection.stale(value.$1, DetailEntry.freshness));
      _canonical.invalidateProjection();
    }
    if (categories.contains(CacheCategory.identity)) {
      for (final e in _canonical.verifiedEntries) {
        if (!selection.matches(e.value['links'] as Map?) ||
            !selection.stale(e.value['saved_ms'], const Duration(hours: 24))) {
          continue;
        }
        _canonical.forgetVerified(e.key);
        final reduced = remainingIdentity(e.value, provider);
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
        if (!selection.itemMatches(entry.item.links) ||
            provider != null &&
                !entry.item.links.containsKey(provider) &&
                entry._pending == null &&
                !(categories.contains(CacheCategory.negative) &&
                    entry._negativeUntil.keys.any(
                      (key) => clearNegative(selection, key, 0),
                    ))) {
          continue;
        }
        if (selection.expiredOnly &&
            !entry.isStale &&
            !entry._negativeUntil.entries.any(
              (e) => clearNegative(selection, e.key, e.value),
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
            (key, until) => clearNegative(selection, key, until),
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
            entry.snapshot = omitProvider(entry.snapshot!, provider);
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
                view[field] = omitProvider(view[field] as Map, provider);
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
      await _cacheStorage.clearDetails(selection, freshness: DetailEntry.freshness);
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
