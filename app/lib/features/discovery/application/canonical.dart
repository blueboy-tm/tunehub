part of 'discovery.dart';

extension CatalogIdentities on Discovery {
  /// Remember artwork only from an existing proven direct page, keyed by the
  /// precise kind, provider and URL. Never use artwork to assert equivalence.
  void _rememberArtworkSample(Json sample) {
    final raw = sample['root'];
    final saved = sample['saved_ms'];
    if (sample['proven'] != true || raw is! Map || saved is! int ||
        saved <= 0 ||
        DateTime.now().millisecondsSinceEpoch - saved >
            const Duration(hours: 24).inMilliseconds ||
        raw['artwork'] is! List) {
      return;
    }
    final kind = MusicKind.values.where((k) => k.plural == raw['kind']).firstOrNull;
    if (kind == null || raw['platform'] is! String || raw['url'] is! String) return;
    // Read only the fields needed for artwork, not a cached release's children.
    final root = Hit(
      kind: kind.plural,
      platform: raw['platform'] as String,
      url: raw['url'] as String,
      id: raw['id']?.toString() ?? '',
      title: raw['title']?.toString() ?? '',
      videoType: raw['video_type']?.toString() ?? '',
      artwork: artworkList(raw['artwork']),
    );
    final images = observedArtwork(root).where((image) =>
        image['provider'] == root.platform && image['entity_url'] == root.url);
    final key = (kind, root.platform, root.url);
    final prior = _directArtwork[key];
    final merged = mergeArtwork([...?prior?.$2, ...images]);
    if (merged.isEmpty) return;
    final stamp = prior != null && prior.$1 > saved ? prior.$1 : saved;
    if (prior != null && prior.$1 == stamp &&
        jsonEncode(prior.$2) == jsonEncode(merged)) {
      return;
    }
    _directArtwork.remove(key);
    _directArtwork[key] = (stamp, merged);
    if (_directArtwork.length > 256) {
      _directArtwork.remove(_directArtwork.keys.first);
    }
    _viewRevision++;
  }

  void _restoreVerified(String key, Json row) {
    final kind = row['kind'];
    if (kind is! String || row['links'] is! Map) return;
    _viewRevision++;
    _verified[key] = row;
    for (final url in rowUrls(row)) {
      _identityKeys['$kind:$url'] = key;
    }
  }

  /// Admit only page-proven relationships or explicit ID-linked search evidence.
  void _rememberVerified(
    MusicKind kind,
    List<Json> sources,
    String reason, {
    String? anchor,
  }) {
    if (sources.length < 2) return;
    final knownKeys = <String>{
      for (final s in sources)
        if (_identityKeys['${kind.name}:${s['url']}'] case final k?)
          if ((_verified[k]?['links'] as Map?)?.containsValue(s['url']) == true)
            k,
    };
    final key =
        knownKeys.firstOrNull ??
        anchor ??
        '${kind.name}:${sources.first['url']}';
    final links = <String, String>{}, metadata = <String, Json>{};
    for (final prior in knownKeys) {
      for (final link in Map<String, String>.from(
        _verified[prior]!['links'] as Map,
      ).entries) {
        if (links.containsKey(link.key) && links[link.key] != link.value) {
          return;
        }
        links[link.key] = link.value;
      }
      metadata.addAll({
        for (final e in (_verified[prior]!['source_rows'] as Map).entries)
          e.key as String: Json.from(e.value as Map),
      });
    }
    for (final s in sources) {
      final provider = s['platform'] as String, url = s['url'] as String;
      if (links.containsKey(provider) && links[provider] != url) return;
      links[provider] = url;
      metadata[url] = preserveFields(metadata[url], s)
        ..remove('linked_recordings');
    }
    final row = <String, dynamic>{
      'kind': kind.name,
      'name': sources.first['name'],
      'links': links,
      'source_rows': metadata,
      'canonical_id': key,
      'evidence': reason,
      'saved_ms': DateTime.now().millisecondsSinceEpoch,
    };
    if (knownKeys.length == 1 &&
        jsonEncode(_verified[key]?['source_rows']) == jsonEncode(metadata)) {
      return;
    }
    for (final old in knownKeys.where((old) => old != key)) {
      _verified.remove(old);
    }
    _restoreVerified(key, row);
    // The disk record and URL index describe the same validated component.
    _persist(
      repository.editCache((records) {
        for (final old in knownKeys) {
          records.remove('v1:verified:$old');
        }
        records['v1:verified:$key'] = row;
      }),
    );
    while (_verified.length > 128) {
      final evicted = _verified.keys.first;
      _verified.remove(evicted);
      _identityKeys.removeWhere(
        (_, v) => v == evicted && !_entries.containsKey(v),
      );
    }
  }

  void _forgetContradictions(ResolvedIdentity identity) {
    final bad = identity.contradictedUrls;
    if (bad.isEmpty || identity.pages.isEmpty) return;
    final kind = identity.selected.kind;
    final valid = identity.links.values.toSet();
    for (final url in bad) {
      final id = _identityKeys['${kind.name}:$url'];
      final old = _verified[id];
      if (old == null || !(old['links'] as Map).values.any(valid.contains)) {
        continue;
      }
      final provider = identity.selected.links.entries
          .firstWhere((e) => e.value == url)
          .key;
      final remaining = omitProvider(old, provider);
      (remaining['source_rows'] as Map).remove(url);
      _identityKeys.removeWhere((_, v) => v == id);
      _verified.remove(id);
      _viewRevision++;
      _identityEpoch++;
      if (enrichment != null && !searching) _searchToken?.cancel();
      _proofSamples.remove(url);
      _engine.invalidateSearch(provider: provider, entityUrls: {url});
      final retain = (remaining['links'] as Map).length >= 2;
      if (retain) _restoreVerified(id!, remaining);
      _persist(
        repository.editCache((entries) {
          final record = 'v1:verified:$id';
          if (retain) {
            entries[record] = remaining;
          } else {
            entries.remove(record);
          }
        }),
      );
      // A stale grouped search hit cannot reinstate the disproved URL while
      // this result page is open. Standalone provider discoveries stay visible.
      final current = search;
      if (current != null) {
        Json detach(Json row) {
          final urls = Map<String, String>.from(row['links'] as Map);
          if (!urls.containsValue(url) || !urls.values.any(valid.contains)) {
            return row;
          }
          final detached = omitProvider(row, provider);
          if (row['profiles'] is List) {
            detached['profiles'] = [
              for (final member in (row['profiles'] as List).whereType<Json>())
                detach(member),
            ];
          }
          return detached;
        }

        search = SearchSnapshot(
          current.stage,
          current.query,
          current.elapsedMs,
          {
            ...current.results,
            kind.plural: [
              for (final row in current.results[kind.plural] ?? []) detach(row),
            ],
          },
          current.providers,
          current.errors,
        );
        searchRows = [
          for (final row in searchRows)
            if (row.kind == kind)
              MusicItem.fromRow(kind, detach(row.toJson()))
            else
              row,
        ];
      }
    }
  }

  void _registerIdentity(ResolvedIdentity identity, {String? anchor}) {
    if (identity.pages.length < 2) return;
    final first =
        identity.pages
            .where(
              (p) => p.root.url == identity.selected.links.values.firstOrNull,
            )
            .firstOrNull ??
        identity.pages.first;
    Json describe(ResolvedPage p) => {
      'platform': p.root.platform,
      'id': p.root.id,
      'url': p.root.url,
      'name': p.root.title,
      'artists': p.root.artists,
      'release_type': p.root.releaseType.name,
      'evidence': p.evidence,
      if (p.root.artwork.isNotEmpty) 'artwork': observedArtwork(p.root),
    };
    final members = [describe(first)];
    for (final page in identity.pages) {
      if (identical(page, first) ||
          members.any((p) => p['platform'] == page.root.platform)) {
        continue;
      }
      if (page.evidence == 'shared_youtube_resource') continue;
      if (page.evidence == 'selected_page' && !provenPagePair(first, page)) {
        continue;
      }
      members.add(describe(page));
    }
    _rememberVerified(
      identity.selected.kind,
      members,
      'direct_identity',
      anchor: anchor,
    );
  }

  void _registerSearchEvidence(Json row) {
    final sources = row['source_rows'] as Map? ?? {};
    for (final pair
        in (row['verified_pairs'] as List? ?? []).whereType<List>()) {
      final refs = [
        for (final url in pair)
          if (sources[url] is Map) Json.from(sources[url] as Map),
      ];
      if (refs.any(
        (s) =>
            s['platform'] == 'Y' &&
            sources.values.any(
              (v) => v['platform'] == 'YM' && v['id'] == s['id'],
            ),
      )) {
        continue;
      }
      if (refs.length == 2 &&
          refs.map((r) => r['platform']).toSet().containsAll({'Y', 'YM'}) &&
          refs[0]['id'] == refs[1]['id']) {
        continue;
      }
      _rememberVerified(MusicKind.artist, refs, 'search_catalog_evidence');
    }
  }

  MusicItem? projectItem(MusicItem item) => _project(item.kind, item.toJson());

  MusicItem? _project(MusicKind kind, Json input) {
    final direct = Map<String, String>.from(input['links'] as Map? ?? {});
    final keys = {
      for (final url in direct.values)
        if (_identityKeys['${kind.name}:$url'] case final key?)
          if ((_verified[key]?['links'] as Map?)?.containsValue(url) == true)
            key,
    };
    final verified = keys.length == 1 ? _verified[keys.single] : null;
    final all = {...direct, ...?verified?['links'] as Map?};
    final aliasY = direct['Y'];
    final verifiedY = verified?['links']?['Y'];
    final aliasAlternative =
        verifiedY != null && aliasY != null && verifiedY != aliasY;
    final facts = preserveFields(
      verified?['source_rows'],
      input['source_rows'],
    );
    final provenance = input['link_provenance'] as Map? ?? {};
    bool allowed(String p) {
      if (!enabled.contains(p)) return false;
      return provenance[p] != 'shared_id_alias' ||
          enabled.contains('YM') ||
          facts[all[p]] != null;
    }

    final links = {
      for (final p in priority)
        if (all[p] is String && allowed(p)) p: all[p] as String,
    };
    if (links.isEmpty) return null;
    final preferred = links.values
        .map((url) => facts[url])
        .whereType<Map>()
        .firstOrNull;
    final artwork = input['artwork'] as Map? ?? {};
    final row = <String, dynamic>{
      ...input,
      'name': preferred?['name'] ?? input['name'],
      'artists': preferred?['artists'] ?? input['artists'] ?? [],
      'links': links,
      if (preferred?['release_type'] != null &&
          preferred!['release_type'] != 'unknown')
        'release_type': preferred['release_type'],
      if (verified != null) 'canonical_id': verified['canonical_id'],
      'source_rows': {
        for (final e in facts.entries)
          if (e.value is Map && allowed(e.value['platform'] as String))
            e.key: e.value,
      },
      'link_provenance': {
        for (final link in links.entries)
          link.key: direct[link.key] == link.value
              ? (provenance[link.key] ?? 'direct_reference')
              : 'verified_page',
      },
      'artwork': {
        for (final link in links.entries)
          link.key: mergeArtwork([
            ...artworkList(facts[link.value]?['artwork']),
            ...artworkList(artwork[link.key]),
            ...?_directArtwork[(kind, link.key, link.value)]?.$2,
          ]),
      },
    };
    for (final field in [
      'alternatives',
      'raw_release_types',
      'selected_links',
    ]) {
      if (input[field] is Map) {
        row[field] = {
          for (final e in (input[field] as Map).entries)
            if (links.containsKey(e.key)) e.key: e.value,
        };
      }
    }
    for (final field in ['profiles', 'recordings', 'releases']) {
      if (input[field] is List) {
        row[field] = [
          for (final part in (input[field] as List).whereType<Map>())
            if ((part['links'] as Map? ?? {}).keys.any(links.containsKey))
              {
                ...part,
                'links': {
                  for (final e in (part['links'] as Map).entries)
                    if (links.containsKey(e.key)) e.key: e.value,
                },
              },
        ];
      }
    }
    if (verified == null) row.remove('canonical_id');
    if (aliasAlternative && links.containsKey('Y')) {
      final alternatives = Json.from(row['alternatives'] as Map? ?? {});
      alternatives['Y'] = {
        ...(alternatives['Y'] as List? ?? []),
        aliasY,
      }.toList();
      row['alternatives'] = alternatives;
    }
    return MusicItem.fromRow(kind, row);
  }

  List<MusicItem> _visible(
    MusicKind kind,
    List<Json> rows, {
    bool preserveSlots = false,
  }) {
    final visible = <MusicItem>[], seen = <String, int>{};
    for (final outer in rows) {
      final profiles = kind == MusicKind.artist
          ? outer['profiles'] as List?
          : null;
      for (final row
          in profiles == null
              ? [outer]
              : [
                  for (final p in profiles.whereType<Map>())
                    {...outer, ...Json.from(p)}
                      ..remove('profiles')
                      ..remove('alternatives'),
                ]) {
        final item = _project(kind, row);
        if (item == null) continue;
        final canonical = item.source['canonical_id'] as String?;
        if (canonical == null || preserveSlots) {
          visible.add(item);
          continue;
        }
        final index = seen[canonical];
        if (index == null) {
          seen[canonical] = visible.length;
          visible.add(item);
          continue;
        }
        final old = visible[index];
        final combined = preserveFields(old.toJson(), item.toJson());
        if (old.source['ranking'] is Map &&
            (old.source['ranking']['score'] as num) >
                (item.source['ranking']?['score'] as num? ?? -1)) {
          combined['ranking'] = old.source['ranking'];
        }
        visible[index] = MusicItem.fromRow(kind, combined);
      }
    }
    return visible;
  }

  Future<void> _enrichSearch(
    SearchSnapshot result,
    CancellationToken token,
    int generation,
  ) async {
    if (searchEvidencePages < 2 || token.isCancelled) return;
    final candidates = searchRows
        .where(
          (r) =>
              r.kind == MusicKind.artist &&
              r.source['ranking'] is Map &&
              r.source['ranking']['name_match'] != 'other' &&
              r.source['ranking']['fan_indicator'] != true,
        )
        .take(12)
        .toList();
    final chosen = <String, String>{};
    final anchor = candidates.firstOrNull;
    if (anchor == null) return;
    bool evidence = false;
    for (final r in candidates.where(
      (r) => norm(r.name) == norm(anchor.name),
    )) {
      if ((r.source['ranking']['linked_works'] as num? ?? 0) > 0 ||
          r.source['ranking']['verified'] == true) {
        evidence = true;
      }
      for (final e in r.links.entries) {
        if (r.source['source_rows']?[e.value] != null &&
            chosen.length < searchEvidencePages) {
          chosen.putIfAbsent(e.key, () => e.value);
        }
      }
    }
    // Prefer a directly returned independent channel over a derived Topic URL.
    for (final r in candidates.where(
      (r) => norm(r.name) == norm(anchor.name),
    )) {
      final y = r.links['Y'];
      if (chosen.containsKey('Y') &&
          y != null &&
          r.links['YM'] == null &&
          r.source['source_rows']?[y]?['platform'] == 'Y') {
        chosen['Y'] = y;
        break;
      }
    }
    final ordered = {
      for (final p in [...priority.where((p) => p != 'Y'), 'Y'])
        if (chosen[p] != null) p: chosen[p]!,
    };
    if (!evidence ||
        chosen.length < 2 ||
        candidates.any(
          (r) =>
              r.source['canonical_id'] != null &&
              chosen.entries.every((e) => r.links[e.key] == e.value),
        )) {
      return;
    }
    final key = jsonEncode([query, ...(chosen.values.toList()..sort())]);
    final now = DateTime.now();
    _evidenceAttempts.removeWhere(
      (_, t) => now.difference(t) >= const Duration(minutes: 5),
    );
    if (_evidenceAttempts.containsKey(key)) return;
    if (_evidenceAttempts.length >= 128) {
      _evidenceAttempts.remove(_evidenceAttempts.keys.first);
    }
    _evidenceAttempts[key] = now;
    final watch = Stopwatch()..start();
    try {
      final identity = await ProviderRequestPolicy.run(
        () => !token.isCancelled,
        () => _engine.resolveIdentity(
          MusicItem(
            kind: MusicKind.artist,
            name: anchor.name,
            links: ordered,
            source: {
              'profile_selection': 'search_group',
              'direct_search_evidence': true,
              'source_rows': {
                for (final r in candidates) ...?r.source['source_rows'] as Map?,
              },
            },
          ),
          mode: IdentityResolutionMode.knownOnly,
          cancellation: token,
        ),
        maxRequests: searchEvidenceRequests,
      );
      if (_disposed || token.isCancelled || generation != _queryGeneration) {
        return;
      }
      for (final page in identity.pages.where(
        (p) => p.sample.children.isNotEmpty,
      )) {
        _proofSamples.remove(page.root.url);
        _proofSamples[page.root.url] = (DateTime.now(), page.sample);
      }
      while (_proofSamples.length > 16) {
        _proofSamples.remove(_proofSamples.keys.first);
      }
      _registerIdentity(identity);
      _publishSearch(result, register: false);
      record('search_identity_evidence', {
        'request_budget': searchEvidenceRequests,
        'elapsed_ms': watch.elapsedMilliseconds,
        'candidates': chosen,
        'providers': identity.providers,
        'unresolved': identity.unresolved,
        'links': identity.links,
      });
      _cacheChanged();
    } catch (error) {
      if (!token.isCancelled && !_disposed) {
        record('search_evidence_error', {'type': error.runtimeType.toString()});
      }
    } finally {
      if (token.isCancelled && identical(_evidenceAttempts[key], now)) {
        _evidenceAttempts.remove(key);
      }
    }
  }

  void _publishSearch(SearchSnapshot result, {bool register = true}) {
    final next = <Json>[];
    for (final kind in MusicKind.values) {
      final rows = result.results[kind.plural] ?? [];
      if (register && kind == MusicKind.artist) {
        for (final row in rows) {
          final profiles = row['profiles'] as List?;
          if (profiles == null) {
            _registerSearchEvidence(row);
          } else {
            for (final part in profiles.whereType<Json>()) {
              _registerSearchEvidence(part);
            }
          }
        }
      }
      next.addAll(_visible(kind, rows).map((r) => r.toJson()));
    }
    final placed = reconcileRows(
      searchRows.map((r) => r.toJson()).toList(),
      next,
      retainUnmatched: (r) =>
          result.stage != 'complete' &&
          (r['links'] as Map).keys.any(
            (p) =>
                enabled.contains(p) &&
                result.providers[p]?['status'] == 'pending',
          ),
    );
    if (!searchOrderLocked) {
      // Keep kind boundaries and native relevance even when a faster catalog
      // originally supplied a homonym. Pagination does not use this sorter.
      final stable = {for (final (i, row) in placed.indexed) row: i};
      placed.sort((a, b) {
        int kindIndex(Json r) =>
            MusicKind.values.byName(r['kind'] as String).index;
        final byKind = kindIndex(a).compareTo(kindIndex(b));
        if (byKind != 0) return byKind;
        if (a['kind'] == 'artist') {
          num score(Json r) =>
              (r['ranking']?['score'] as num? ?? 0) +
              (r['canonical_id'] == null ? 0 : 6);
          final cmp = score(b).compareTo(score(a));
          if (cmp != 0) return cmp;
          final pref = priority
              .indexOf((a['links'] as Map).keys.first)
              .compareTo(priority.indexOf((b['links'] as Map).keys.first));
          if (pref != 0) return pref;
        }
        return stable[a]!.compareTo(stable[b]!);
      });
    }
    searchRows = [
      for (final row in placed)
        ?_project(MusicKind.values.byName(row['kind'] as String), row),
    ];
  }
}
