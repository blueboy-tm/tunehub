import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:tunehub_core/tunehub_core.dart';

import 'artwork_cache.dart';
import 'provider_policy.dart';
import 'repository.dart';

part 'cache_control.dart';
part 'canonical.dart';

const providerNames = {
  'YM': 'YouTube Music',
  'Y': 'YouTube',
  'Spotify': 'Spotify',
  'SC': 'SoundCloud',
};

class Discovery extends ChangeNotifier {
  final LocalRepository repository;
  final IdentityCacheStore identityStore;
  final ArtworkCache? _artwork;
  bool artworkAllowed(String provider) =>
      !_disposed && enabled.contains(provider);
  ArtworkCache get artwork => _artwork ?? ArtworkCache.instance;
  final Map<String, DetailProvider> _adapters;
  final Duration debounce;
  final int searchEvidencePages, searchEvidenceRequests;
  Future<void>? enrichment;
  final _evidenceAttempts = <String, DateTime>{};
  final Future<String> Function(String json)? saveReport;
  final _entries = <String, DetailEntry>{};
  final _proofSamples = <String, (DateTime, SourceDetail)>{};
  final _verified = <String, Json>{};
  // Exact provider page artwork only, not a new cross-provider identity index.
  // Restored from the existing proven source samples on disk.
  final _directArtwork = <(MusicKind, String, String), (int, List<Json>)>{};
  bool searchOrderLocked = false;
  final _identityKeys = <String, String>{};
  final _diagnostics = <Json>[];
  late UnifiedMusicSearch _engine;
  List<String> priority = providerNames.keys.toList();
  Set<String> enabled = providerNames.keys.toSet();
  ThemeMode theme = ThemeMode.system;
  bool persian = false;
  List<String> history = [];
  int searchLimit = 128;
  void setSearchLimit(int entries) {
    searchLimit = entries.clamp(16, 256);
    _engine.setSearchCacheLimit(searchLimit);
    _persist(
      repository.write(Collection.settings, 'search_cache', {
        'entries': searchLimit,
      }),
    );
    notifyListeners();
  }

  int artworkLimitMiB = 64;
  void setArtworkLimit(int limit) {
    artworkLimitMiB = limit.clamp(8, 128);
    PaintingBinding.instance.imageCache.maximumSizeBytes =
        artworkLimitMiB * 1024 * 1024;
    _persist(
      repository.write(Collection.settings, 'artwork', {
        'memory_mib': artworkLimitMiB,
      }),
    );
    notifyListeners();
  }

  Timer? _timer;
  CancellationToken? _searchToken;
  Future<void>? _maintenance;
  int _queryGeneration = 0;
  int _identityEpoch = 0;
  int _viewRevision = 0;
  int _policyGeneration = 0;
  bool _disposed = false;
  String query = '';
  bool searching = false;
  SearchSnapshot? search;
  String? searchError;

  Discovery(
    this.repository,
    this.identityStore,
    List<DetailProvider> adapters, {
    this.debounce = const Duration(milliseconds: 300),
    this.saveReport,
    this.searchEvidencePages = 4,
    this.searchEvidenceRequests = 40,
    ArtworkCache? artworkCache,
  }) : _artwork = artworkCache,
       _adapters = {for (final adapter in adapters) adapter.platform: adapter} {
    _buildEngine();
  }

  Future<void> restore() async {
    final saved = await repository.read(Collection.settings, 'providers');
    if (saved != null) {
      final order = (saved['order'] as List? ?? []).whereType<String>().where(
        providerNames.containsKey,
      );
      priority = {...order, ...providerNames.keys}.toList();
      enabled = (saved['enabled'] as List? ?? priority)
          .whereType<String>()
          .where(providerNames.containsKey)
          .toSet();
      theme = ThemeMode.values.firstWhere(
        (mode) => mode.name == saved['theme'],
        orElse: () => ThemeMode.system,
      );
      persian = saved['persian'] == true;
      _engine.close();
      _buildEngine();
    }
    final searchPreferences = await repository.read(
      Collection.settings,
      'search_cache',
    );
    searchLimit = (searchPreferences?['entries'] as int? ?? 128).clamp(16, 256);
    _engine.setSearchCacheLimit(searchLimit);
    final artwork = await repository.read(Collection.settings, 'artwork');
    artworkLimitMiB = (artwork?['memory_mib'] as int? ?? 64).clamp(8, 128);
    PaintingBinding.instance.imageCache.maximumSizeBytes =
        artworkLimitMiB * 1024 * 1024;
    final store = repository.store;
    if (store is ManagedCacheStore) {
      for (final record in (await store.entries()).entries) {
        if (record.key.startsWith('v1:verified:')) {
          _restoreVerified(
            record.key.substring('v1:verified:'.length),
            record.value,
          );
          continue;
        }
        const prefix = 'v1:catalog:';
        if (!record.key.startsWith(prefix)) continue;
        for (final sample in
            (record.value['source_samples'] as Map? ?? {}).values.whereType<Map>()) {
          _rememberArtworkSample(Json.from(sample));
        }
        final item = record.value['snapshot']?['item'];
        if (item is Map && item['links'] is Map && item['kind'] is String) {
          _indexLinks(
            record.key.substring(prefix.length),
            item['kind'] as String,
            (item['links'] as Map).values.whereType<String>(),
          );
        }
      }
    }
    history = (await repository.list(
      Collection.history,
    )).map((row) => row['query'] as String).toList();
    if (!_disposed) notifyListeners();
  }

  void _buildEngine() =>
      _engine = _createEngine()..setSearchCacheLimit(searchLimit);

  UnifiedMusicSearch _createEngine({String? only}) {
    final generation = _policyGeneration;
    return UnifiedMusicSearch(
      identityCacheStore: identityStore,
      providers: [
        for (final key in priority)
          if (enabled.contains(key) &&
              _adapters.containsKey(key) &&
              (only == null || only == key))
            PolicyProvider(
              _adapters[key]!,
              (platform) =>
                  !_disposed &&
                  generation == _policyGeneration &&
                  enabled.contains(platform),
            ),
      ],
    );
  }

  void updateSettings({
    List<String>? order,
    Set<String>? active,
    ThemeMode? mode,
    bool? usePersian,
  }) {
    if (order != null || active != null) {
      final nextOrder = {
        ...(order ?? priority).where(providerNames.containsKey),
        ...providerNames.keys,
      }.toList();
      final nextEnabled = (active ?? enabled)
          .where(providerNames.containsKey)
          .toSet();
      final changed =
          enabled.length != nextEnabled.length ||
          !enabled.containsAll(nextEnabled);
      final rerun = changed || searching;
      priority = nextOrder;
      enabled = nextEnabled;
      _policyGeneration++;
      final old = _engine;
      _buildEngine();
      _engine.reuseSearchResults(old);
      old.close();
      for (final entry in _entries.values) {
        entry.invalidate(keepSources: true);
        if (changed && entry.observed && enabled.isNotEmpty) {
          unawaited(entry.load());
        }
      }
      _timer?.cancel();
      _searchToken?.cancel();
      _queryGeneration++;
      searching = false;
      if (rerun) {
        submit(query, keepVisible: true);
      } else if (search case final previous?) {
        searchRows = [];
        _publishSearch(previous, register: false);
      }
    }
    theme = mode ?? theme;
    persian = usePersian ?? persian;
    _persist(
      repository.write(Collection.settings, 'providers', {
        'order': priority,
        'enabled': enabled.toList(),
        'theme': theme.name,
        'persian': persian,
      }),
    );
    notifyListeners();
  }

  void _persist(Future<void> write) {
    unawaited(
      write.catchError((Object error) {
        if (!_disposed) {
          record('storage_error', {'type': error.runtimeType.toString()});
        }
      }),
    );
  }

  void _cacheChanged() {
    if (!_disposed) notifyListeners();
  }

  List<Json> get diagnostics => List.unmodifiable(_diagnostics);
  void record(String stage, Json data) {
    _diagnostics.add({
      'stage': stage,
      'at': DateTime.now().toUtc().toIso8601String(),
      ...data,
    });
    if (_diagnostics.length > 150) _diagnostics.removeAt(0);
  }

  String exportDiagnostics() => const JsonEncoder.withIndent('  ').convert({
    'schema': 1,
    'providers': priority,
    'enabled': enabled.toList(),
    'events': diagnostics,
  });

  List<MusicItem> searchRows = const [];

  void submit(String value, {bool keepVisible = false}) {
    _timer?.cancel();
    _searchToken?.cancel();
    final generation = ++_queryGeneration;
    final identityEpoch = _identityEpoch;
    enrichment = null;
    searchOrderLocked = false;
    query = value.trim();
    search = null;
    searchRows = keepVisible
        ? [for (final old in searchRows) ?_project(old.kind, old.toJson())]
        : const [];
    searchError = null;
    searching = query.isNotEmpty && enabled.isNotEmpty;
    notifyListeners();
    if (!searching) return;
    final watch = Stopwatch()..start();
    int? firstContentMs;
    final text = query;
    final token = CancellationToken();
    _searchToken = token;
    _timer = Timer(debounce, () async {
      await _maintenance;
      if (_disposed || generation != _queryGeneration) return;
      history = [
        text,
        ...history.where((row) => row != text),
      ].take(30).toList();
      _persist(
        repository.remember(Collection.history, {'query': text}, 'query'),
      );
      try {
        await for (final result in _engine.searchStream(
          text,
          cancellation: token,
        )) {
          if (_disposed || generation != _queryGeneration) return;
          search = result;
          _publishSearch(result, register: identityEpoch == _identityEpoch);
          if (searchRows.isNotEmpty) {
            firstContentMs ??= watch.elapsedMilliseconds;
          }
          searching = result.stage != 'complete';
          if (!searching) {
            record('search', {
              'elapsed_ms': result.elapsedMs,
              'first_content_ms': firstContentMs,
              'providers': result.providers,
              'errors': result.errors,
            });
          }
          notifyListeners();
          if (!searching && identityEpoch == _identityEpoch) {
            enrichment = _enrichSearch(result, token, generation);
          }
        }
      } catch (error) {
        if (_disposed || generation != _queryGeneration) return;
        searchError = 'Search failed. Try again.';
        searching = false;
        record('search_error', {'type': error.runtimeType.toString()});
        notifyListeners();
      }
    });
  }

  void _indexLinks(String key, String kind, Iterable<String> urls) {
    for (final url in urls) {
      _identityKeys.putIfAbsent('$kind:$url', () => key);
    }
  }

  String keyFor(MusicItem item) {
    final urls = item.links.values
        .map((link) => '${item.kind.name}:$link')
        .toList();
    final key =
        urls.map((url) => _identityKeys[url]).nonNulls.firstOrNull ??
        (urls.isEmpty
            ? '${item.kind.name}:${item.name}:${item.artists.join(',')}'
            : urls.first);
    if (urls.isNotEmpty) _identityKeys.putIfAbsent(urls.first, () => key);
    return key;
  }

  DetailEntry entryFor(MusicItem item) {
    final key = keyFor(item);
    final entry = _entries.remove(key) ?? DetailEntry(this, key, item);
    _entries[key] = entry;
    if (_entries.length > 60) {
      final evictable = _entries.entries
          .where((entry) => entry.key != key && entry.value.canEvict)
          .firstOrNull;
      if (evictable != null) {
        _entries.remove(evictable.key);
        _identityKeys.removeWhere(
          (_, value) => value == evictable.key && !_verified.containsKey(value),
        );
        evictable.value.dispose();
      }
    }
    entry.rememberSelection(item);
    return entry;
  }

  DetailEntry open(MusicItem item) {
    final entry = entryFor(item);
    final key = entry.key;
    _persist(
      repository.remember(Collection.recent, {
        'key': key,
        ...item.toJson(),
      }, 'key'),
    );
    _persist(repository.rememberEntity(key, item.toJson()));
    unawaited(entry.load());
    return entry;
  }

  Map<String, SourceDetail> knownAlbumDetails(MusicItem item) {
    if (item.kind != MusicKind.album) return const {};
    final eligible = item.links.entries
        .where((link) => enabled.contains(link.key))
        .map((link) => link.value)
        .toSet();
    return {
      for (final entry in _entries.values)
        if (!entry.isStale)
          for (final source
              in entry._live?.sources.values ?? const <SourceDetail>[])
            for (final album in source.children)
              if (eligible.contains(album.url) &&
                  album.kind == 'albums' &&
                  album.releaseTracks.isNotEmpty)
                album.url: SourceDetail(
                  album,
                  children: [source.root],
                  metadata: album.releaseMetadata,
                ),
    };
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _searchToken?.cancel();
    for (final entry in _entries.values) {
      entry.dispose();
    }
    _engine.close();
    for (final adapter in _adapters.values) {
      adapter.close();
    }
    super.dispose();
  }
}

class DetailEntry extends ChangeNotifier {
  static const freshness = Duration(minutes: 15);
  final Discovery discovery;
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
  DetailOptions get _savedOptions {
    final limits = snapshot?['catalog_limits'] as Map? ?? {};
    return DetailOptions(
      trackLimit: limits['tracks'] as int? ?? 100,
      albumLimit: limits['albums'] as int? ?? 30,
      expandAlbums: limits['expand_albums'] as int? ?? 5,
    );
  }

  DetailOptions _expanded(DetailOptions options) => DetailOptions(
    trackLimit: (options.trackLimit + 100).clamp(1, 500),
    albumLimit: (options.albumLimit + 30).clamp(1, 200),
    expandAlbums: (options.expandAlbums + 5).clamp(0, 100),
  );
  bool get canExpand {
    if (snapshot == null || discovery.enabled.isEmpty) return false;
    final limits = _savedOptions;
    if (seed.kind == MusicKind.artist) {
      return limits.trackLimit < 500 || limits.albumLimit < 200;
    }
    return seed.kind == MusicKind.album &&
        limits.trackLimit < 500 &&
        rows(MusicKind.track).length >= limits.trackLimit;
  }

  bool get observed => hasListeners;
  bool get canEvict => !hasListeners && _pending == null;

  bool get cached => snapshot != null && _live == null;
  bool get isStale =>
      _saved != null && DateTime.now().difference(_saved!) >= freshness;

  MusicItem? get visibleItem => discovery._project(seed.kind, item.toJson());
  final _views = <String, List<MusicItem>>{};
  (Json?, int, int)? _viewVersion;

  List<MusicItem> _section(MusicKind kind, String field) {
    final version = (
      snapshot,
      discovery._policyGeneration,
      discovery._viewRevision,
    );
    if (version != _viewVersion) {
      _views.clear();
      _viewVersion = version;
    }
    return _views.putIfAbsent(
      field,
      () => discovery._visible(kind, [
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

  Future<void> load({
    bool force = false,
    bool more = false,
    String? target,
    IdentityResolutionMode mode = IdentityResolutionMode.automatic,
    CachePolicy cachePolicy = CachePolicy.reuse,
  }) {
    final maintenance = discovery._maintenance;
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
      final disk = await discovery.repository.detail(key);
      if (token.isCancelled || _disposed) return;
      if (disk?['negative_until'] is Map) {
        _negativeUntil.addAll(
          Map<String, int>.from(disk!['negative_until'] as Map),
        );
      }
      if (disk != null && disk['snapshot'] is Map && disk['saved_ms'] is int) {
        snapshot = Json.from(disk['snapshot'] as Map);
        final beforeArtwork = discovery._viewRevision;
        for (final e in (disk['source_samples'] as Map? ?? {}).entries) {
          if (e.key is String && e.value is Map) {
            final sample = Json.from(e.value as Map);
            _savedSamples[e.key as String] = sample;
            discovery._rememberArtworkSample(sample);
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
        if (discovery._viewRevision != beforeArtwork) {
          if (discovery.search case final existing?) {
            discovery._publishSearch(existing, register: false);
          }
          discovery._cacheChanged();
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
            .where(discovery._adapters.containsKey)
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
        ? discovery._engine
        : discovery._createEngine(only: target);
    final policy = _policy;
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
                    .expand(_rowUrls)
                    .toSet()
              : const <String>{};
          published[kind.plural] = reconcileRows(
            oldRows
                .where((row) => !_rowUrls(row).any(alternateUrls.contains))
                .toList(),
            newRows,
            authoritative:
                ordered ||
                (seed.kind == MusicKind.artist &&
                    kind != MusicKind.artist &&
                    _saved == null &&
                    !more),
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
              .expand(_rowUrls)
              .toSet();
          final oldAlternatives = (previous?['alternate_tracks'] as List? ?? [])
              .whereType<Map>()
              .map(Json.from)
              .where((row) => !_rowUrls(row).any(mainUrls.contains))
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
          error = 'Enable a provider with a known link to refresh this item.';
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
              for (final e in discovery._proofSamples.entries)
                if (DateTime.now().difference(e.value.$1) <
                        const Duration(minutes: 5) &&
                    selection.links.containsValue(e.key))
                  e.key: e.value.$2,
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
            final preview = await engine.previewCatalog(
              partial,
              options: options,
            );
            publish(preview);
          },
          refreshIdentity: force,
          cancellation: token,
        );
        if (token.isCancelled) return;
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
        error = 'Details are unavailable. Saved information is still shown.';
        discovery.record('detail_unavailable', {'providers': result.providers});
        return;
      }
      if (target == null || retryMissing) {
        _live = result;
        _previousSources = null;
      }
      discovery._forgetContradictions(result.identity);
      for (final url in result.identity.contradictedUrls) {
        _savedSamples.remove(url);
      }
      discovery._registerIdentity(result.identity, anchor: key);
      publish(result);
      discovery._indexLinks(key, seed.kind.name, item.links.values);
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
        if (freshSources.containsKey(root.url) &&
            _savedSamples.containsKey(root.url)) {
          continue;
        }
        if (result.providers[root.platform]?['status'] == 'error') continue;
        _savedSamples[root.url] = {
          'saved_ms': DateTime.now().millisecondsSinceEpoch,
          'root': root.toJson(),
          'children': source.children.map((h) => h.toJson()).toList(),
          'metadata': source.metadata,
          'warnings': source.warnings,
          'proven': result.identity.pages.any(
            (p) =>
                p.root.url == root.url &&
                p.evidence != 'shared_youtube_resource',
          ),
        };
      }
      for (final sample in _savedSamples.values) {
        discovery._rememberArtworkSample(sample);
      }
      // Reproject search, catalog and recently viewed representations after
      // exact-page artwork improves, even for a single-provider entity.
      if (discovery.search case final existing?) {
        discovery._publishSearch(existing, register: false);
      }
      discovery._cacheChanged();
      discovery._persist(
        discovery.repository.writeDetail(key, {
          'source_samples': Map.of(_savedSamples),
          'saved_ms': _saved!.millisecondsSinceEpoch,
          'policy': _signature,
          'selection': seed.toJson(),
          'policy_schema': 1,
          'presentation_schema': 2,
          'snapshot': _displaySnapshot(snapshot!),
          'negative_until': Map.of(_negativeUntil),
        }),
      );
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
        error = 'Could not refresh details. Try again.';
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
    super.dispose();
  }
}

/// Preserve values absent from a partial or sparse update.
Json preserveFields(Object? older, Object? newer) {
  final result = older is Map ? Json.from(older) : <String, dynamic>{};
  if (newer is! Map) return result;
  for (final field in newer.entries) {
    final key = field.key as String;
    final value = field.value;
    if (value == null || value == '' || (value is List && value.isEmpty)) {
      continue;
    }
    if (key == 'artwork') {
      final old = result[key];
      result[key] = value is List
          ? mergeArtwork([...artworkList(old), ...value])
          : {
              ...?old as Map?,
              if (value is Map)
                for (final e in value.entries)
                  e.key: mergeArtwork([
                    ...artworkList(old is Map ? old[e.key] : null),
                    ...artworkList(e.value),
                  ]),
            };
    } else {
      result[key] = value is Map ? preserveFields(result[key], value) : value;
    }
  }
  return result;
}

Set<String> _rowUrls(Json row) => {
  ...(row['links'] as Map? ?? {}).values.whereType<String>(),
  for (final urls
      in (row['alternatives'] as Map? ?? {}).values.whereType<List>())
    ...urls.whereType<String>(),
};

/// Maintain existing slots by provider URL, even when the primary URL changes.
List<Json> reconcileRows(
  List<Json> before,
  List<Json> after, {
  bool authoritative = false,
  bool Function(Json)? retainUnmatched,
}) {
  final byUrl = <String, List<int>>{};
  for (final (index, row) in before.indexed) {
    for (final url in _rowUrls(row)) {
      (byUrl[url] ??= []).add(index);
    }
  }
  final freshUrls = after.expand(_rowUrls).toSet();
  final claimed = <int>{};
  final placed = <int, Json>{};
  final appended = <Json>[];
  final sequence = <Json>[];
  for (final row in after) {
    final urls = _rowUrls(row);
    final matches = {
      for (final url in urls)
        for (final index in byUrl[url] ?? const <int>[])
          if (!claimed.contains(index) &&
              (before[index]['kind'] == null ||
                  row['kind'] == null ||
                  before[index]['kind'] == row['kind']))
            index,
    }.toList()..sort();
    final index = matches.firstOrNull;
    final old = index == null ? null : before[index];
    final fresh = preserveFields(old, row);
    final predecessors = authoritative
        ? [?old]
        : matches.map((index) => before[index]);
    bool related(Object? url) => urls.contains(url) || !freshUrls.contains(url);
    final links = {
      for (final source in predecessors)
        for (final entry in (source['links'] as Map? ?? {}).entries)
          if (related(entry.value)) entry.key: entry.value,
      ...(row['links'] as Map? ?? {}),
    };
    final alternatives = <Object?, Set<String>>{};
    for (final source in [row, ...predecessors]) {
      for (final (provider, url) in (source['links'] as Map? ?? {}).entries.map(
        (e) => (e.key, e.value),
      )) {
        if (url is String && links[provider] != url && related(url)) {
          (alternatives[provider] ??= {}).add(url);
        }
      }
      for (final entry in (source['alternatives'] as Map? ?? {}).entries) {
        (alternatives[entry.key] ??= {}).addAll(
          (entry.value as List).whereType<String>().where(related),
        );
      }
    }
    for (final entry in alternatives.entries) {
      entry.value.remove(links[entry.key]);
    }
    fresh['links'] = links;
    fresh['alternatives'] = {
      for (final entry in alternatives.entries)
        if (entry.value.isNotEmpty) entry.key: entry.value.toList(),
    };
    if ((fresh['alternatives'] as Map).isEmpty) fresh.remove('alternatives');
    fresh['presentation_id'] =
        old?['presentation_id'] ?? urls.firstOrNull ?? row['name'];
    if (index != null) {
      claimed.addAll(authoritative ? [index] : matches);
      placed[index] = fresh;
    } else {
      appended.add(fresh);
    }
    sequence.add(fresh);
  }
  return [
    if (authoritative) ...sequence,
    for (final (index, row) in before.indexed)
      if (!authoritative && placed.containsKey(index))
        placed[index]!
      else if (!claimed.contains(index) &&
          retainUnmatched?.call(row) == true &&
          (!authoritative || !_rowUrls(row).any(freshUrls.contains)))
        row,
    if (!authoritative) ...appended,
  ];
}

Json _displaySnapshot(Json snapshot) {
  final sources = snapshot['sources'] as Map? ?? {};
  return {
    for (final field in snapshot.entries)
      if (field.key != 'identity' && field.key != 'sources')
        field.key: field.value,
    'sources': {
      for (final source in sources.entries)
        source.key: Json.from(source.value as Map)..remove('items'),
    },
  };
}
