import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../artwork/data/artwork_cache.dart';
import '../../../core/provider_policy/provider_policy.dart';
import '../../../core/storage/local_repository.dart';

import 'package:tunehub_app/core/diagnostics/diagnostics_log.dart';
import 'package:tunehub_app/core/localization/locale_preference.dart';

import 'package:tunehub_app/features/discovery/domain/row_reconciliation.dart';
import 'package:tunehub_app/features/cache/domain/cache_selection.dart';
import 'package:tunehub_app/features/cache/data/cache_storage_service.dart';

import 'package:tunehub_app/features/discovery/domain/canonical_repository.dart';
import 'detail_registry.dart';
import 'package:tunehub_app/core/storage/maintenance_queue.dart';
import 'detail_entry.dart';
import 'detail_session.dart';
import 'package:tunehub_app/features/settings/data/settings_storage.dart';

export 'detail_entry.dart';
export 'package:tunehub_app/features/discovery/domain/row_reconciliation.dart' show preserveFields, reconcileRows;
export 'package:tunehub_app/features/cache/domain/cache_selection.dart' show CacheSelection;

import 'package:tunehub_app/core/provider_policy/provider_selection.dart';

export 'package:tunehub_app/core/provider_policy/provider_selection.dart';

part 'cache_control.dart';
part 'canonical.dart';

class Discovery extends ChangeNotifier implements DetailSession {
  final LocalRepository repository;
  late final _settingsStorage = SettingsStorage(repository);
  final IdentityCacheStore identityStore;
  late final _cacheStorage = CacheStorageService(repository, identityStore);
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
  // Narrow notifications of canonical facts, not library responsibilities.
  final void Function(Json row)? onVerifiedIdentity;
  final void Function(MusicKind kind, Set<String> valid, Set<String> rejected)?
      onIdentityContradiction;
  late final _entries = DetailRegistry<DetailEntry>(
    canEvict: (entry) => entry.canEvict,
    onEvict: (key, entry) {
      _canonical.releaseUnverifiedKey(key);
      entry.dispose();
    },
  );
  final _proofSamples = <String, (DateTime, SourceDetail)>{};
  final _canonical = CanonicalRepository();

  /// Only return registry-proven membership, not an indexed search alias.
  Json? verifiedIdentityRow(MusicKind kind, String provider, String url) {
    final row = _canonical.verifiedRow(_canonical.verifiedKey(kind, url));
    if (row == null || row['links']?[provider] != url) return null;
    return Json.from(row);
  }

  /// Pass already-known art to reference-only views without fetching or
  /// changing the durable library record.
  void rememberPresentedTrackArtwork(MusicItem item, String provider, String page) {
    if (artworkAllowed(provider)) {
      _canonical.rememberPresentedTrackArtwork(item, provider, page);
    }
  }

  bool searchOrderLocked = false;
  final _diagnostics = DiagnosticsLog();
  late UnifiedMusicSearch _engine;
  ProviderSelection _providerSelection = ProviderSelection();
  ProviderSelection get providerSelection => _providerSelection;
  @override
  List<String> get priority => _providerSelection.priority;
  @override
  Set<String> get enabled => _providerSelection.enabled;
  ThemeMode theme = ThemeMode.system;
  String localeTag = LocalePreference.system;
  List<String> history = [];
  int _recentRevision = 0;
  int get recentRevision => _recentRevision;
  int searchLimit = 128;
  void setSearchLimit(int entries) {
    searchLimit = SettingsStorage.boundSearch(entries);
    _engine.setSearchCacheLimit(searchLimit);
    _persist(_settingsStorage.writeSearchLimit(searchLimit));
    notifyListeners();
  }

  int artworkLimitMiB = 64;
  void setArtworkLimit(int limit) {
    artworkLimitMiB = SettingsStorage.boundArtwork(limit);
    PaintingBinding.instance.imageCache.maximumSizeBytes =
        artworkLimitMiB * 1024 * 1024;
    _persist(_settingsStorage.writeArtworkLimit(artworkLimitMiB));
    notifyListeners();
  }

  Timer? _timer;
  CancellationToken? _searchToken;
  final _maintenanceQueue = MaintenanceQueue();
  Future<void>? get _maintenance => _maintenanceQueue.pending;
  int _queryGeneration = 0;
  int _identityEpoch = 0;
  int get _viewRevision => _canonical.revision;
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
    this.onVerifiedIdentity,
    this.onIdentityContradiction,
    this.searchEvidencePages = 4,
    this.searchEvidenceRequests = 40,
    ArtworkCache? artworkCache,
  }) : _artwork = artworkCache,
       _adapters = {for (final adapter in adapters) adapter.platform: adapter} {
    _buildEngine();
  }

  Future<void> restore() async {
    final saved = await _settingsStorage.readPreferences();
    if (saved != null) {
      _providerSelection = saved.providers;
      theme = ThemeMode.values.firstWhere(
        (mode) => mode.name == saved.themeName,
        orElse: () => ThemeMode.system,
      );
      localeTag = saved.localeTag;
      _engine.close();
      _buildEngine();
    }
    searchLimit = await _settingsStorage.readSearchLimit();
    _engine.setSearchCacheLimit(searchLimit);
    artworkLimitMiB = await _settingsStorage.readArtworkLimit();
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
    String? languageTag,
  }) {
    if (order != null || active != null) {
      final next = _providerSelection.update(order: order, active: active);
      final changed = !_providerSelection.sameEnabledAs(next);
      final rerun = changed || searching;
      _providerSelection = next;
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
    if (languageTag != null) {
      localeTag = LocalePreference.normalize(languageTag);
    }
    _persist(_settingsStorage.writePreferences(
      _providerSelection, themeName: theme.name, localeTag: localeTag,
    ));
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
    if (_disposed) return;
    for (final entry in _entries.values.toList()) {
      entry.notifyPlaybackProjection();
    }
    notifyListeners();
  }

  List<Json> get diagnostics => _diagnostics.events;
  @override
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
    // A refresh can retain only the same query; never leak a previous query.
    keepVisible = keepVisible && query == value.trim();
    searchOrderLocked = keepVisible && searchRows.isNotEmpty;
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
        searchError = 'search_failed';
        searching = false;
        record('search_error', {'type': error.runtimeType.toString()});
        notifyListeners();
      }
    });
  }

  void _indexLinks(String key, String kind, Iterable<String> urls) =>
      _canonical.indexLinks(key, kind, urls);

  String keyFor(MusicItem item) => _canonical.keyFor(item);

  DetailEntry entryFor(MusicItem item) {
    final key = keyFor(item);
    final entry = _entries.obtain(key, () => DetailEntry(this, key, item));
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
      }, 'key').then((_) {
        if (_disposed) return;
        _recentRevision++;
        notifyListeners();
      }),
    );
    _persist(repository.rememberEntity(key, item.toJson()));
    unawaited(entry.load());
    return entry;
  }

  @override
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
              in entry.liveSources)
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
  int get policyGeneration => _policyGeneration;
  @override
  int get viewRevision => _viewRevision;
  @override
  Future<void>? get maintenance => _maintenance;
  @override
  bool hasAdapter(String provider) => _adapters.containsKey(provider);
  @override
  MusicItem? project(MusicKind kind, Json row) => _project(kind, row);
  @override
  List<MusicItem> visible(MusicKind kind, List<Json> rows, {
    bool preserveSlots = false,
  }) => _visible(kind, rows, preserveSlots: preserveSlots);
  @override
  Future<Json?> readDetail(String key) => repository.detail(key);
  @override
  void saveDetail(String key, Json row) => _persist(repository.writeDetail(key, row));
  @override
  UnifiedMusicSearch engineFor({String? only}) =>
      only == null ? _engine : _createEngine(only: only);
  @override
  Map<String, SourceDetail> knownProofSamples(MusicItem selection) => {
    for (final e in _proofSamples.entries)
      if (DateTime.now().difference(e.value.$1) < const Duration(minutes: 5) &&
          selection.links.containsValue(e.key))
        e.key: e.value.$2,
  };
  @override
  void rememberArtworkSample(Json sample) => _rememberArtworkSample(sample);
  @override
  void reprojectAfterDetail() {
    if (search case final existing?) {
      _publishSearch(existing, register: false);
    }
    _cacheChanged();
  }
  @override
  void forgetContradictions(ResolvedIdentity identity) => _forgetContradictions(identity);
  @override
  void registerIdentity(ResolvedIdentity identity, {String? anchor}) =>
      _registerIdentity(identity, anchor: anchor);
  @override
  void indexLinks(String key, String kind, Iterable<String> urls) =>
      _indexLinks(key, kind, urls);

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
