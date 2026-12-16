part of 'discovery.dart';

extension CatalogIdentities on Discovery {
  void _rememberArtworkSample(Json sample) => _canonical.rememberArtworkSample(sample);

  void _restoreVerified(String key, Json row) =>
      _canonical.restoreVerified(key, row);

  void _rememberVerified(
    MusicKind kind,
    List<Json> sources,
    String reason, {
    String? anchor,
  }) {
    final change = _canonical.rememberVerified(
      kind, sources, reason,
      anchor: anchor,
      hasOpenEntry: _entries.containsKey,
    );
    if (change == null) return;
    onVerifiedIdentity?.call(change.row);
    _persist(repository.editCache((records) {
      for (final old in change.replacedKeys) {
        records.remove('v1:verified:$old');
      }
      records['v1:verified:${change.key}'] = change.row;
    }));
  }

  void _forgetContradictions(ResolvedIdentity identity) {
    final bad = identity.contradictedUrls;
    if (bad.isEmpty || identity.pages.isEmpty) return;
    final kind = identity.selected.kind;
    final valid = identity.links.values.toSet();
    // Personal proof may outlive the cache; publish even if no cached row
    // remains. Only actual identity contradictions reach this callback.
    onIdentityContradiction?.call(kind, valid, bad);
    for (final url in bad) {
      final id = _canonical.verifiedKey(kind, url);
      final old = _canonical.verifiedRow(id);
      if (old == null || !(old['links'] as Map).values.any(valid.contains)) {
        continue;
      }
      final provider = identity.selected.links.entries
          .firstWhere((e) => e.value == url)
          .key;
      final remaining = remainingIdentity(old, provider);
      _canonical.forgetVerified(id);
      _canonical.invalidateProjection();
      _identityEpoch++;
      if (enrichment != null && !searching) _searchToken?.cancel();
      _proofSamples.remove(url);
      _engine.invalidateSearch(provider: provider, entityUrls: {url});
      if (remaining != null) _restoreVerified(id!, remaining);
      _persist(
        repository.editCache((entries) {
          final record = 'v1:verified:$id';
          if (remaining != null) {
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
    final kind = identity.selected.kind;
    final direct = identity.pages.where(
      (page) =>
          page.root.kind == kind.plural &&
          (kind == MusicKind.track
              ? const {'selected_page', 'recording_metadata', 'recording_isrc'}
                  .contains(page.evidence)
              : page.evidence != 'shared_youtube_resource' &&
                  page.evidence != 'shared_id_alias'),
    );
    final first =
        direct
            .where(
              (p) => p.root.url == identity.selected.links.values.firstOrNull,
            )
            .firstOrNull ??
        direct.firstOrNull;
    if (first == null) return;
    Json describe(ResolvedPage p, {ResolvedPage? peer}) => {
      'platform': p.root.platform,
      'id': p.root.id,
      'url': p.root.url,
      'name': p.root.title,
      'artists': p.root.artists,
      'release_type': p.root.releaseType.name,
      'evidence': p.evidence,
      if (kind == MusicKind.track && p.root.isrc.isNotEmpty)
        'isrc': p.root.isrc,
      if (peer != null) 'shared_with': peer.root.url,
      if (p.root.artwork.isNotEmpty) 'artwork': observedArtwork(p.root),
    };
    final members = [describe(first)];
    for (final page in direct) {
      if (identical(page, first) ||
          members.any((p) => p['platform'] == page.root.platform)) {
        continue;
      }
      if (page.evidence == 'selected_page' && !provenPagePair(first, page)) {
        continue;
      }
      members.add(describe(page));
    }
    if (kind == MusicKind.track) {
      for (final page in identity.pages) {
        if (members.any((member) => member['platform'] == page.root.platform)) {
          continue;
        }
        final peer = directSharedTrackPeer(identity, page);
        if (peer != null &&
            members.any((member) => member['url'] == peer.root.url)) {
          members.add(describe(page, peer: peer));
        }
      }
    }
    _rememberVerified(kind, members, 'direct_identity', anchor: anchor);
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

  MusicItem? _project(MusicKind kind, Json input) =>
      _canonical.projector(providerSelection).project(kind, input);

  List<MusicItem> _visible(
    MusicKind kind,
    List<Json> rows, {
    bool preserveSlots = false,
  }) => _canonical.projector(providerSelection).visible(
    kind, rows, preserveSlots: preserveSlots,
  );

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
          (r['links'] as Map).keys.any(
            (p) => enabled.contains(p) &&
                (result.providers[p]?['status'] == 'error' ||
                 result.providers[p]?['status'] == 'partial' ||
                 (result.stage != 'complete' &&
                  result.providers[p]?['status'] == 'pending')),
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
    // The first useful publication may be ranked; subsequent publications
    // reconcile in place. Explicit fresh searches reset the lock.
    if (searchRows.isNotEmpty) searchOrderLocked = true;
  }
}
