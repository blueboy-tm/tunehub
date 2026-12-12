import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../artwork/data/artwork_cache.dart';
import '../../../core/provider_policy/provider_policy.dart';
import '../../../core/storage/local_repository.dart';

import 'package:tunehub_app/core/diagnostics/diagnostics_log.dart';

import 'package:tunehub_app/features/discovery/domain/row_reconciliation.dart';
import 'package:tunehub_app/features/cache/domain/cache_selection.dart';

export 'package:tunehub_app/features/discovery/domain/row_reconciliation.dart' show preserveFields, reconcileRows;
export 'package:tunehub_app/features/cache/domain/cache_selection.dart' show CacheSelection;

part 'detail_entry.dart';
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
  final _diagnostics = DiagnosticsLog();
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

  List<Json> get diagnostics => _diagnostics.events;
  void record(String stage, Json data) => _diagnostics.record(stage, data);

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
