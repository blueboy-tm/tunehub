import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/core/storage/cache_types.dart';
import 'package:tunehub_app/features/cache/data/cache_storage_service.dart';
import 'package:tunehub_app/features/cache/domain/cache_selection.dart';
import '../domain/canonical_repository.dart';
import '../domain/catalog_limits.dart';
import '../domain/row_reconciliation.dart';
import 'detail_session.dart';
import 'possible_source_view.dart';

class _PlaybackObservers extends ChangeNotifier {
  bool get observed => hasListeners;
  void publish() => notifyListeners();
}

class DetailEntry extends ChangeNotifier {
  final _playbackObservers = _PlaybackObservers();

  void addPlaybackListener(VoidCallback listener) => _playbackObservers.addListener(listener);
  void notifyPlaybackProjection() {
    if (!_disposed) _playbackObservers.publish();
  }

  void removePlaybackListener(VoidCallback listener) => _playbackObservers.removeListener(listener);

  @override
  void notifyListeners() {
    super.notifyListeners();
    if (!_disposed) _playbackObservers.publish();
  }
  static const freshness = Duration(minutes: 15);
  final DetailSession discovery;
  final String key;
  final MusicItem seed;
  late MusicItem item = seed;
  Json? snapshot;
  ResolvedCatalog? _live;
  ResolvedCatalog? _previousSources;
  DateTime? _saved;
  String? _signature;
  Future<void>? _pending;
  CancellationToken? _token;
  bool loading = false;
  bool _disposed = false;
  String? error;
  final _savedSamples = <String, Json>{};
  List<PossibleSourceView> _possibleSources = const [];

  List<PossibleSourceView> get possibleSources {
    if (_possibleSources.isEmpty) return const [];
    final verified = visibleItem?.links ?? item.links;
    return [
      for (final candidate in _possibleSources)
        if (discovery.enabled.contains(candidate.provider) &&
            !verified.containsKey(candidate.provider))
          candidate,
    ];
  }

  void _updatePossibleSources(ResolvedIdentity identity, {String? target, bool progressive = false}) {
    if (seed.kind != MusicKind.track) return;
    final candidates = identity.possibleSources
        .map(PossibleSourceView.fromCandidate)
        .where((source) => target == null || source.provider == target)
        .toList();
    final replaced = {
      ...identity.links.keys,
      if (!progressive) ...candidates.map((source) => source.provider),
      for (final report in identity.providers.entries)
        if ((target == null || report.key == target) &&
            (report.value['identity_queries'] as List? ?? [])
                .whereType<Map>()
                .any((query) => query['error'] == null &&
                    (query['warnings'] as Map? ?? {}).isEmpty))
          report.key,
    };
    _possibleSources = [
      for (final source in _possibleSources)
        if (!replaced.contains(source.provider) &&
            !candidates.any((candidate) => candidate.provider == source.provider && candidate.id == source.id) &&
            !(identity.unresolved[source.provider] ?? []).any(
              (entry) => entry['url'] == source.url && entry['reason'] != 'page_unavailable',
            ))
          source,
      ...candidates,
    ];
  }

  Map<String, SourceDetail> _freshSamples({bool activeOnly = true}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return {
      for (final row in _savedSamples.values)
        if (row['saved_ms'] is int &&
            now - (row['saved_ms'] as int) < freshness.inMilliseconds &&
            row['root'] is Map &&
            (!activeOnly ||
                discovery.enabled.contains(row['root']['platform'])) &&
            row['root']['url'] == item.links[row['root']['platform']])
          row['root']['url'] as String: SourceDetail(
            Hit.fromJson(Json.from(row['root'] as Map)),
            children: [
              for (final h in (row['children'] as List).whereType<Map>())
                Hit.fromJson(Json.from(h)),
            ],
            metadata: Json.from(row['metadata'] as Map? ?? {}),
            warnings: Map<String, String>.from(row['warnings'] as Map? ?? {}),
          ),
    };
  }

  final _negativeUntil = <String, int>{};
  final _evidenceBackoff = <String, int>{};

  String _negativeKey(String policy, MusicItem selection, String provider) {
    final anchors = selection.links.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return jsonEncode([
      policy,
      [
        for (final anchor in anchors) [anchor.key, anchor.value],
      ],
      provider,
    ]);
  }

  DetailEntry(this.discovery, this.key, this.seed);

  void rememberSelection(MusicItem selection) {
    item = MusicItem(
      kind: seed.kind,
      name: item.name,
      artists: item.artists.isEmpty ? selection.artists : item.artists,
      links: {...selection.links, ...item.links},
      source: preserveFields(selection.source, item.source),
    );
  }

  String get _policy => (discovery.enabled.toList()..sort()).join(',');
  DetailOptions get _savedOptions => CatalogLimits.restore(snapshot);

  DetailOptions _expanded(DetailOptions options) => CatalogLimits.expand(options);

  bool get canExpand => CatalogLimits.canExpand(
    kind: seed.kind,
    limits: _savedOptions,
    hasSnapshot: snapshot != null,
    hasEnabledProviders: discovery.enabled.isNotEmpty,
    trackCount: () => rows(MusicKind.track).length,
  );

  bool get observed => hasListeners;
  bool get canEvict => !hasListeners && !_playbackObservers.observed && _pending == null;

  bool get cached => snapshot != null && _live == null;
  bool get isStale =>
      _saved != null && DateTime.now().difference(_saved!) >= freshness;

  MusicItem? get visibleItem => discovery.project(seed.kind, item.toJson());
  final _views = <String, List<MusicItem>>{};
  (Json?, int, int)? _viewVersion;

  List<MusicItem> _section(MusicKind kind, String field) {
    final version = (
      snapshot,
      discovery.policyGeneration,
      discovery.viewRevision,
    );
    if (version != _viewVersion) {
      _views.clear();
      _viewVersion = version;
    }
    return _views.putIfAbsent(
      field,
      () => discovery.visible(kind, [
        for (final row in (snapshot?[field] as List? ?? []).whereType<Map>())
          Json.from(row),
      ], preserveSlots: seed.kind == MusicKind.album && field == 'tracks'),
    );
  }

  List<MusicItem> rows(MusicKind kind) => _section(kind, kind.plural);
  List<MusicItem> get alternateTracks =>
      _section(MusicKind.track, 'alternate_tracks');

  List<String> get retryableProviders {
    final reports = snapshot?['providers'] as Map? ?? {};
    return discovery.priority.where((p) {
      final report = reports[p];
      if (report is! Map ||
          !discovery.enabled.contains(p) ||
          (!item.links.containsKey(p) &&
              !(snapshot?['failed_identity_providers'] as List? ?? []).contains(
                p,
              ))) {
        return false;
      }
      final pages = report['pages'] as Map? ?? {};
      return report['status'] == 'error' ||
          (snapshot?['failed_identity_providers'] as List? ?? []).contains(p) ||
          pages.values.whereType<Map>().any((page) => page['error'] != null);
    }).toList();
  }

  void notifyCacheChange() => notifyListeners();

  bool get hasPendingLoad => _pending != null;

  /// Playback uses the existing bounded identity/catalog path and joins
  /// already-running Detail work, including on explicit retry.
  Future<void> discoverForPlayback({bool retry = false}) =>
      _pending ?? load(force: retry);

  /// Only cancel work started by playback if nobody else observes it.
  /// Shared detail work is allowed to finish, but the player detaches.
  void cancelPlaybackDiscovery(Future<void> work) {
    if (!_disposed && !observed && !_playbackObservers.observed && identical(_pending, work)) {
      invalidate(keepSources: true);
    }
  }

  Future<void> load({
    bool force = false,
    bool more = false,
    String? target,
    IdentityResolutionMode mode = IdentityResolutionMode.automatic,
    CachePolicy cachePolicy = CachePolicy.reuse,
  }) {
    final maintenance = discovery.maintenance;
    if (maintenance != null) {
      return maintenance.then<void>((_) async {
        if (_disposed) return;
        await load(
          force: force,
          more: more,
          target: target,
          mode: mode,
          cachePolicy: cachePolicy,
        );
      });
    }
    if (mode == IdentityResolutionMode.missingOnly &&
        discovery.enabled.every(item.links.containsKey) &&
        snapshot != null) {
      return Future.value();
    }
    if (mode != IdentityResolutionMode.automatic ||
        cachePolicy == CachePolicy.bypass) {
      force = true;
    }
    if (target != null &&
        (!discovery.enabled.contains(target) ||
            (!retryableProviders.contains(target) &&
                !(force && item.links.containsKey(target))))) {
      return Future.value();
    }
    final pending = _pending;
    if (pending != null && force) {
      invalidate();
    } else if (pending != null) {
      discovery.record('detail_coalesced', {'kind': seed.kind.name});
      return pending;
    }
    final token = CancellationToken();
    _token = token;
    final operation = _load(
      token,
      force: force,
      more: more,
      target: target,
      mode: mode,
    );
    _pending = operation;
    unawaited(
      operation.whenComplete(() {
        if (identical(_pending, operation)) _pending = null;
      }),
    );
    return operation;
  }

  Future<void> _load(
    CancellationToken token, {
    required bool force,
    required bool more,
    required String? target,
    required IdentityResolutionMode mode,
    Set<String> retryEvidenceFor = const {},
  }) async {
    final watch = Stopwatch()..start();
    if (snapshot == null) {
      final disk = await discovery.readDetail(key);
      if (token.isCancelled || _disposed) return;
      if (disk?['negative_until'] is Map) {
        _negativeUntil.addAll(
          Map<String, int>.from(disk!['negative_until'] as Map),
        );
      }
      if (disk != null && disk['snapshot'] is Map && disk['saved_ms'] is int) {
        snapshot = Json.from(disk['snapshot'] as Map);
        final beforeArtwork = discovery.viewRevision;
        for (final e in (disk['source_samples'] as Map? ?? {}).entries) {
          if (e.key is String && e.value is Map) {
            final sample = Json.from(e.value as Map);
            _savedSamples[e.key as String] = sample;
            discovery.rememberArtworkSample(sample);
          }
        }
        _saved = DateTime.fromMillisecondsSinceEpoch(disk['saved_ms'] as int);
        _signature =
            seed.kind == MusicKind.album && disk['presentation_schema'] != 2
            ? null
            : disk['policy'] as String?;
        final negative = disk['negative_until'] as Map? ?? {};
        for (final row in negative.entries) {
          if (row.key is String && row.value is int) {
            _negativeUntil[row.key as String] = row.value as int;
          }
        }
        final stored = snapshot?['item'];
        if (stored is Map) {
          item = MusicItem.fromRow(seed.kind, Json.from(stored));
        }
        final cachedPolicy = _signature?.split(',') ?? const <String>[];
        if (disk['policy_schema'] != 1 &&
            cachedPolicy.any((provider) => !item.links.containsKey(provider))) {
          _signature = null;
        }
        if (discovery.viewRevision != beforeArtwork) {
          discovery.reprojectAfterDetail();
        }
        discovery.record('catalog_cache_hit', {
          'age_ms': DateTime.now().difference(_saved!).inMilliseconds,
        });
        notifyListeners();
      }
    }
    if (!force &&
        retryEvidenceFor.isEmpty &&
        !more &&
        target == null &&
        _saved != null &&
        !isStale &&
        _signature != null &&
        discovery.enabled
            .where(discovery.hasAdapter)
            .every(
              (p) =>
                  (item.links.containsKey(p) &&
                      _signature!.split(',').contains(p)) ||
                  ((_negativeUntil[_negativeKey(_policy, item, p)] ??
                          _evidenceBackoff[_negativeKey(_policy, item, p)] ??
                          0) >
                      DateTime.now().millisecondsSinceEpoch),
            )) {
      discovery.record('detail_fetch_avoided', {'kind': seed.kind.name});
      return;
    }
    if (discovery.enabled.isEmpty) return;
    if (!force &&
        !more &&
        target == null &&
        !isStale &&
        ((_live ?? _previousSources) != null || _savedSamples.isNotEmpty)) {
      mode = IdentityResolutionMode.missingOnly;
    }
    final retryMissing = target != null && !item.links.containsKey(target);
    if (retryMissing) mode = IdentityResolutionMode.missingOnly;
    final engine = target == null || retryMissing
        ? discovery.engineFor()
        : discovery.engineFor(only: target);
    final policy = _policy;
    final generation = discovery.policyGeneration;
    loading = true;
    error = null;
    notifyListeners();
    try {
      int? firstContentMs;
      void publish(ResolvedCatalog update) {
        if (token.isCancelled || _disposed) return;
        final fresh = update.toJson();
        final published = Json.from(fresh);
        final previous = snapshot;
        final oldSources = previous?['sources'] as Map? ?? {};
        final newSources = fresh['sources'] as Map? ?? {};
        published['sources'] = {
          ...oldSources,
          for (final source in newSources.entries)
            source.key: preserveFields(oldSources[source.key], source.value),
        };
        if (target != null) {
          published['catalog_limits'] =
              previous?['catalog_limits'] ?? fresh['catalog_limits'];
          final priorReports = previous?['providers'] as Map? ?? {};
          if (update.providers.containsKey(target)) {
            published['providers'] = {
              ...priorReports,
              target: update.providers[target],
            };
          }
        }
        final failed = update.providers.entries
            .where(
              (entry) => [
                'partial',
                'error',
                'pending',
                'not_requested',
                'unresolved',
              ].contains(entry.value['status']),
            )
            .map((entry) => entry.key)
            .toSet();
        for (final kind in MusicKind.values) {
          final ordered =
              seed.kind == MusicKind.album && kind == MusicKind.track;
          final oldRows = (previous?[kind.plural] as List? ?? [])
              .whereType<Map>()
              .map((row) => Json.from(row))
              .toList();
          final newRows = published[kind.plural] as List<Json>? ?? [];
          final alternateUrls = ordered
              ? (fresh['alternate_tracks'] as List<Json>? ?? [])
                    .expand(rowUrls)
                    .toSet()
              : const <String>{};
          published[kind.plural] = reconcileRows(
            oldRows
                .where((row) => !rowUrls(row).any(alternateUrls.contains))
                .toList(),
            newRows,
            // Keep authoritative identity semantics, independently of
            // progressive presentation ordering. Only albums need native
            // track sequence to override the first published slots.
            authoritative:
                ordered ||
                (seed.kind == MusicKind.artist &&
                    kind != MusicKind.artist &&
                    _saved == null &&
                    !more),
            preserveOrder: !ordered,
            retainUnmatched: (row) =>
                (more && seed.kind == MusicKind.artist) ||
                (row['links'] as Map).keys.any(
                  (p) =>
                      !discovery.enabled.contains(p) ||
                      failed.contains(p) ||
                      (target != null && p != target),
                ),
          );
        }
        if (seed.kind == MusicKind.album) {
          final mainUrls = (published['tracks'] as List<Json>)
              .expand(rowUrls)
              .toSet();
          final oldAlternatives = (previous?['alternate_tracks'] as List? ?? [])
              .whereType<Map>()
              .map(Json.from)
              .where((row) => !rowUrls(row).any(mainUrls.contains))
              .toList();
          published['alternate_tracks'] = reconcileRows(
            oldAlternatives,
            fresh['alternate_tracks'] as List<Json>? ?? [],
            retainUnmatched: (row) => (row['links'] as Map).keys.any(
              (p) =>
                  !discovery.enabled.contains(p) ||
                  failed.contains(p) ||
                  (target != null && p != target),
            ),
          );
        }
        item = MusicItem(
          kind: seed.kind,
          name: update.item.name,
          artists: update.item.artists.isEmpty
              ? item.artists
              : update.item.artists,
          links: {
            for (final link in item.links.entries)
              if (!(update.identity.unresolved[link.key] ?? const <Json>[]).any(
                (reason) =>
                    reason['url'] == link.value &&
                    reason['reason'] != 'page_unavailable',
              ))
                link.key: link.value,
            ...update.item.links,
          },
          source: preserveFields(item.source, update.item.source),
        );
        final priorFailures =
            (previous?['failed_identity_providers'] as List? ?? [])
                .whereType<String>()
                .toSet();
        for (final (provider, report) in update.identity.providers.entries.map(
          (entry) => (entry.key, entry.value),
        )) {
          if (target != null && target != provider) continue;
          final attempts = (report['attempts'] as List? ?? []).whereType<Map>();
          if ((attempts.any((attempt) => attempt['status'] == 'error') ||
                  report['search_error'] != null ||
                  (report['search_warnings'] as Map? ?? {}).isNotEmpty) &&
              !update.identity.links.containsKey(provider)) {
            priorFailures.add(provider);
          } else if (update.identity.links.containsKey(provider)) {
            priorFailures.remove(provider);
          }
        }
        published['failed_identity_providers'] = priorFailures.toList();
        published['item'] = item.toJson();
        published['fields'] = {
          for (final root in (published['sources'] as Map).entries)
            root.key: {
              for (final field in ['duration_ms', 'year', 'isrc', 'artists'])
                if ((root.value as Map)[field] != null) field,
              for (final field
                  in ((root.value as Map)['metadata'] as Map? ?? {}).keys)
                field,
            }.toList(),
        };
        snapshot = published;
        if (firstContentMs == null && update.sources.isNotEmpty) {
          firstContentMs = watch.elapsedMilliseconds;
        }
        notifyListeners();
      }

      final prior = _live ?? _previousSources;
      final freshSources =
          mode == IdentityResolutionMode.missingOnly && !isStale
          ? {
              ..._freshSamples(),
              for (final source
                  in prior?.sources.values ?? const <SourceDetail>[])
                if (discovery.enabled.contains(source.root.platform) &&
                    item.links[source.root.platform] == source.root.url)
                  source.root.url: source,
            }
          : const <String, SourceDetail>{};
      ResolvedCatalog result;
      if (more && _live != null) {
        result = await engine.loadMoreCatalog(
          _live!,
          options: _expanded(_live!.options),
          cancellation: token,
          onUpdate: publish,
        );
      } else {
        final selection = MusicItem(
          kind: seed.kind,
          name: item.name,
          artists: item.artists,
          source:
              mode == IdentityResolutionMode.revalidate &&
                  seed.kind == MusicKind.artist
              ? {...item.source, 'profile_selection': 'search_group'}
              : {
                  ...item.source,
                  if (freshSources.isNotEmpty)
                    'validated_urls': [
                      for (final p
                          in prior?.identity.pages ?? const <ResolvedPage>[])
                        if (p.evidence != 'shared_youtube_resource') p.root.url,
                      for (final row in _savedSamples.values)
                        if (row['proven'] == true) row['root']['url'],
                    ],
                },
          links: {
            for (final provider
                in mode == IdentityResolutionMode.revalidate
                    ? {...seed.links.keys, ...item.links.keys}
                    : item.links.keys)
              if (discovery.enabled.contains(provider) &&
                  (target == null || retryMissing || provider == target))
                provider: item.links[provider]!,
          },
        );
        final references = _freshSamples(
          activeOnly: false,
        ).values.where((s) => !discovery.enabled.contains(s.root.platform));
        if (selection.links.isEmpty &&
            references.isEmpty &&
            mode != IdentityResolutionMode.revalidate) {
          error = 'detail_provider_required';
          return;
        }
        final reusable = force
            ? const <String, SourceDetail>{}
            : discovery.knownAlbumDetails(selection);
        if (reusable.isNotEmpty) {
          discovery.record('album_catalog_sample_reused', {
            'known_pages': reusable.length,
          });
        }
        final options = more
            ? _expanded(_savedOptions)
            : freshSources.isNotEmpty
            ? _savedOptions
            : const DetailOptions();
        final identity = await engine.resolveIdentity(
          selection,
          mode: mode,
          knownSamples: {
            if (!force)
              ...discovery.knownProofSamples(selection),
            ...freshSources,
          },
          referenceSamples: selection.links.isEmpty
              ? references.toList()
              : const [],
          cachePolicy: force ? CachePolicy.bypass : CachePolicy.reuse,
          resolveMissing: target == null,
          knownAlbumDetails: reusable,
          searchKnownProviders: false,
          skipIdentitySearchFor: retryMissing
              ? discovery.enabled.difference({target})
              : force
              ? const {}
              : {
                  for (final provider in discovery.enabled)
                    if (retryEvidenceFor.isNotEmpty &&
                            !retryEvidenceFor.contains(provider) ||
                        (_negativeUntil[_negativeKey(
                                  policy,
                                  selection,
                                  provider,
                                )] ??
                                0) >
                            DateTime.now().millisecondsSinceEpoch)
                      provider,
                },
          onProgress: (partial) async {
            if (token.isCancelled || _disposed ||
                generation != discovery.policyGeneration) {
              return;
            }
            if (partial.possibleSources.isNotEmpty) {
              _updatePossibleSources(partial, target: target, progressive: true);
              notifyListeners();
              return;
            }
            final preview = await engine.previewCatalog(
              partial,
              options: options,
            );
            publish(preview);
          },
          refreshIdentity: force,
          cancellation: token,
        );
        if (token.isCancelled || _disposed ||
            generation != discovery.policyGeneration) {
          return;
        }
        _updatePossibleSources(identity, target: target);
        final now = DateTime.now().millisecondsSinceEpoch;
        _negativeUntil.removeWhere((_, expiry) => expiry <= now);
        for (final entry in identity.providers.entries) {
          final validated = MusicItem(
            kind: selection.kind,
            name: selection.name,
            links: {
              for (final e in selection.links.entries)
                if (!(identity.unresolved[e.key] ?? []).any(
                  (r) =>
                      r['url'] == e.value && r['reason'] != 'page_unavailable',
                ))
                  e.key: e.value,
              ...identity.links,
            },
          );
          final negativeKey = _negativeKey(policy, validated, entry.key);
          final attempted =
              (entry.value['identity_queries'] as List? ?? []).isNotEmpty ||
              (entry.value['attempts'] as List? ?? []).isNotEmpty;
          final failed =
              entry.value['search_error'] != null ||
              (entry.value['search_warnings'] as Map? ?? {}).isNotEmpty ||
              (entry.value['attempts'] as List? ?? []).whereType<Map>().any(
                (attempt) => attempt['status'] == 'error',
              );
          if (attempted &&
              !failed &&
              !selection.links.containsKey(entry.key) &&
              entry.value['status'] == 'not_found') {
            _negativeUntil[negativeKey] = DateTime.now()
                .add(const Duration(minutes: 5))
                .millisecondsSinceEpoch;
          } else if (attempted &&
              !failed &&
              entry.value['status'] == 'unresolved') {
            _evidenceBackoff[negativeKey] =
                now + const Duration(minutes: 1).inMilliseconds;
          } else if (identity.links.containsKey(entry.key)) {
            _evidenceBackoff.remove(negativeKey);
            _negativeUntil.remove(negativeKey);
          }
        }
        result = await engine.fetchResolvedCatalog(
          identity,
          freshSources: freshSources,
          options: options,
          cancellation: token,
          onUpdate: publish,
        );
      }
      if (token.isCancelled || _disposed) return;
      if (result.sources.isEmpty) {
        error = 'detail_unavailable';
        discovery.record('detail_unavailable', {'providers': result.providers});
        return;
      }
      if (target == null || retryMissing) {
        _live = result;
        _previousSources = null;
      }
      discovery.forgetContradictions(result.identity);
      for (final url in result.identity.contradictedUrls) {
        _savedSamples.remove(url);
      }
      discovery.registerIdentity(result.identity, anchor: key);
      publish(result);
      discovery.indexLinks(key, seed.kind.name, item.links.values);
      if (target == null) {
        _signature =
            mode == IdentityResolutionMode.knownOnly &&
                !discovery.enabled.every(item.links.containsKey)
            ? null
            : policy;
      }
      if (target == null || _saved == null) _saved = DateTime.now();
      for (final source in result.sources.values) {
        final root = source.root;
        final page = result.identity.pages
            .where((p) => p.root.url == root.url)
            .firstOrNull;
        final sharedPeer = page == null
            ? null
            : directSharedTrackPeer(result.identity, page);
        final sharedEvidence = <String, dynamic>{
          if (sharedPeer != null) 'identity_evidence': 'shared_youtube_resource',
          if (sharedPeer != null) 'shared_with': sharedPeer.root.url,
        };
        if (freshSources.containsKey(root.url) &&
            _savedSamples.containsKey(root.url)) {
          if (sharedPeer != null) {
            _savedSamples[root.url]!.addAll({...sharedEvidence, 'proven': false});
          }
          continue;
        }
        if (result.providers[root.platform]?['status'] == 'error') continue;
        _savedSamples[root.url] = {
          'saved_ms': DateTime.now().millisecondsSinceEpoch,
          'root': root.toJson(),
          'children': source.children.map((h) => h.toJson()).toList(),
          'metadata': source.metadata,
          'warnings': source.warnings,
          'proven': page != null && page.evidence != 'shared_youtube_resource',
          ...sharedEvidence,
        };
      }
      for (final sample in _savedSamples.values) {
        discovery.rememberArtworkSample(sample);
      }
      // Reproject search, catalog and recently viewed representations after
      // exact-page artwork improves, even for a single-provider entity.
      discovery.reprojectAfterDetail();
      discovery.saveDetail(key, {
          'source_samples': Map.of(_savedSamples),
          'saved_ms': _saved!.millisecondsSinceEpoch,
          'policy': _signature,
          'selection': seed.toJson(),
          'policy_schema': 1,
          'presentation_schema': 2,
          'snapshot': displaySnapshot(snapshot!),
          'negative_until': Map.of(_negativeUntil),
        });
      discovery.record(
        more
            ? 'pagination'
            : target != null
            ? 'provider_retry'
            : 'detail',
        {
          'target': ?target,
          'elapsed_ms': watch.elapsedMilliseconds,
          'identity': result.identity.providers,
          'identity_cache_hit': result.identity.cacheHit,
          'providers': result.providers,
          'entity_key': key,
          'unresolved': result.identity.unresolved,
          'first_useful_ms': result.firstUsefulMs,
          'first_content_ms': firstContentMs,
          'merge_elapsed_us': result.mergeElapsedUs,
        },
      );
      if (mode == IdentityResolutionMode.automatic &&
          !more &&
          !force &&
          target == null &&
          result.identity.unresolved.values
              .expand((v) => v)
              .any((r) => r['reason'] == 'insufficient_page_evidence') &&
          result.identity.pages.any(
            (p) =>
                (result
                        .sources['${p.root.platform}:${p.root.id}']
                        ?.children
                        .length ??
                    0) >
                p.sample.children.length,
          )) {
        await _load(
          token,
          force: false,
          more: false,
          target: null,
          mode: IdentityResolutionMode.missingOnly,
          retryEvidenceFor: {
            for (final e in result.identity.unresolved.entries)
              if (e.value.any(
                (r) => r['reason'] == 'insufficient_page_evidence',
              ))
                e.key,
          },
        );
      }
    } catch (failure) {
      if (!token.isCancelled && !_disposed) {
        error = 'detail_refresh_failed';
        discovery.record('detail_error', {
          'type': failure.runtimeType.toString(),
        });
      }
    } finally {
      if (target != null && !retryMissing) engine.close();
      if (!token.isCancelled && !_disposed) {
        loading = false;
        notifyListeners();
      }
    }
  }

  Iterable<SourceDetail> get liveSources =>
      _live?.sources.values ?? const <SourceDetail>[];

  /// Invalidate only this entry's cached state; the coordinator handles
  /// global request generations and durable cache maintenance.
  void applyCacheSelection(CacheSelection selection) {
    final categories = selection.categories;
    final provider = selection.provider;
    final clearsSources = categories.any(
      {CacheCategory.catalog, CacheCategory.identity, CacheCategory.metadata}.contains,
    );
    if (!selection.itemMatches(item.links) ||
        provider != null &&
            !item.links.containsKey(provider) &&
            !(clearsSources && _possibleSources.any((source) => source.provider == provider)) &&
            _pending == null &&
            !(categories.contains(CacheCategory.negative) &&
                _negativeUntil.keys.any(
                  (key) => clearNegative(selection, key, 0),
                ))) {
      return;
    }
    if (selection.expiredOnly &&
        !isStale &&
        !_negativeUntil.entries.any(
          (e) => clearNegative(selection, e.key, e.value),
        )) {
      return;
    }
    invalidate();
    if (clearsSources) {
      _savedSamples.removeWhere(
        (_, row) => provider == null || row['root']['platform'] == provider,
      );
      _possibleSources = provider == null ? const [] :
          _possibleSources.where((source) => source.provider != provider).toList();
    }
    if (categories.contains(CacheCategory.negative)) {
      _evidenceBackoff.clear();
      _negativeUntil.removeWhere(
        (key, until) => clearNegative(selection, key, until),
      );
    }
    if (categories.contains(CacheCategory.catalog) &&
        selection.stale(
          _saved?.millisecondsSinceEpoch,
          DetailEntry.freshness,
        )) {
      if (provider != null &&
          item.links.keys.any((p) => p != provider) &&
          snapshot != null) {
        snapshot = omitProvider(snapshot!, provider);
      } else {
        snapshot = null;
        _saved = null;
      }
      _signature = null;
    }
    if (!selection.expiredOnly &&
        (categories.contains(CacheCategory.identity) ||
            categories.contains(CacheCategory.metadata))) {
      final view = snapshot == null
          ? null
          : Json.from(snapshot!);
      if (categories.contains(CacheCategory.identity)) {
        item = provider == null
            ? seed
            : MusicItem.fromRow(seed.kind, {
                ...item.toJson(),
                'links': {...item.links}
                  ..remove(provider)
                  ..addAll(seed.links),
              });
        view?.remove('identity');
        if (view != null) view['item'] = item.toJson();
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
      snapshot = view;
      _signature = null;
    }
    if (categories.contains(CacheCategory.negative)) {
      _signature = null;
    }
    notifyCacheChange();
  }

  void invalidate({bool keepSources = false}) {
    _previousSources = keepSources ? (_live ?? _previousSources) : null;
    _token?.cancel();
    _pending = null;
    _live = null;
    loading = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _token?.cancel();
    _playbackObservers.dispose();
    super.dispose();
  }
}
