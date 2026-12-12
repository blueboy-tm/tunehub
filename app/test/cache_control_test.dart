import 'dart:async';
import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/artwork/data/artwork_cache.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_core/identity_file_store.dart';
import 'package:tunehub_core/tunehub_core.dart';

import 'provider_matrix_test.dart' show MatrixProvider, setup, waitForSearch;

MusicItem artist(MatrixProvider p) => MusicItem(
  kind: MusicKind.artist,
  name: 'Artist',
  links: {p.platform: p.profile.url},
);
final dataCategories = CacheCategory.values.toSet()
  ..removeAll({CacheCategory.artwork, CacheCategory.decodedArtwork});

class LibraryProvider extends MatrixProvider {
  LibraryProvider(super.platform);
  Completer<SourceDetail>? pendingPage;

  @override
  Future<SourceDetail> fetchDetail(
    MusicItem item,
    String url,
    DetailOptions options,
  ) async {
    if (item.kind == MusicKind.artist) {
      return super.fetchDetail(item, url, options);
    }
    operation('detail');
    final root = Hit(
      kind: item.kind.plural,
      platform: platform,
      id: item.kind.name,
      title: item.name,
      url: url,
      artists: ['Artist'],
      durationMs: 188000,
      rawReleaseType: item.kind == MusicKind.album ? 'album' : '',
    );
    return SourceDetail(
      root,
      children: item.kind == MusicKind.album ? [page(1).children.first] : [],
    );
  }

  @override
  Future<SourceDetail> extendDetail(
    MusicItem item,
    String url,
    DetailOptions options,
    SourceDetail previous,
  ) async {
    if (pendingPage == null) {
      return super.extendDetail(item, url, options, previous);
    }
    operation('page');
    return pendingPage!.future;
  }
}

class MockArtwork extends Fake implements ArtworkCache {
  bool filesCleared = false, decodedCleared = false;
  @override
  Future<void> clear({
    String? provider,
    Set<String>? urls,
    bool expiredOnly = false,
    bool files = true,
    bool decoded = true,
  }) async {
    filesCleared = files;
    decodedCleared = decoded;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'all 128 category selections under all 16 active provider policies',
    () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      for (var mask = 0; mask < 16; mask++) {
        final mocks = [for (final p in platforms) MatrixProvider(p)];
        final active = {
          for (final (i, p) in platforms.indexed)
            if (mask & (1 << i) != 0) p,
        };
        final repository = LocalRepository(MemoryIdentityCacheStore());
        final ids = MemoryIdentityCacheStore();
        final artwork = MockArtwork();
        final app = Discovery(
          repository,
          ids,
          mocks,
          artworkCache: artwork,
          debounce: Duration.zero,
        );
        app.updateSettings(active: active);
        for (
          var choice = 0;
          choice < 1 << CacheCategory.values.length;
          choice++
        ) {
          final categories = {
            for (final (i, c) in CacheCategory.values.indexed)
              if (choice & (1 << i) != 0) c,
          };
          final item = artist(mocks.first);
          await ids.write('id', {
            'saved_ms': now,
            'pages': [
              {'root': mocks.first.profile.toJson()},
            ],
          });
          await repository.writeDetail('item', {
            'saved_ms': now,
            'snapshot': {
              'item': item.toJson(),
              'tracks': [],
              'sources': {'YM:id': {}},
            },
            'negative_until': {'negative': now + 60000},
          });
          app.submit('query-$choice');
          await waitForSearch(app);
          artwork.filesCleared = false;
          artwork.decodedCleared = false;
          final before = [for (final p in mocks) p.requests];
          await app.clearCached(CacheSelection(categories));
          final usage = await app.cacheUsage();
          for (final c in [
            CacheCategory.catalog,
            CacheCategory.metadata,
            CacheCategory.negative,
            CacheCategory.identity,
          ]) {
            expect(
              usage[c]!.entries,
              categories.contains(c) ? 0 : 1,
              reason: '$mask/$choice/${c.name}',
            );
          }
          expect(
            usage[CacheCategory.search]!.entries == 0,
            active.isEmpty || categories.contains(CacheCategory.search),
          );
          expect(
            artwork.filesCleared,
            categories.contains(CacheCategory.artwork),
          );
          expect(
            artwork.decodedCleared,
            categories.contains(CacheCategory.decodedArtwork),
          );
          expect([for (final p in mocks) p.requests], before);
          for (final p in mocks) {
            expect(p.requests, active.contains(p.platform) ? choice + 1 : 0);
          }
        }
        app.dispose();
      }
    },
  );

  test(
    'fresh missing-only resolution reuses known catalog and secondary URLs survive restart',
    () async {
      final sc = MatrixProvider('SC'), ym = MatrixProvider('YM');
      final store = LocalRepository(MemoryIdentityCacheStore()),
          ids = MemoryIdentityCacheStore();
      final app = Discovery(store, ids, [sc, ym]);
      app.updateSettings(active: {'SC'});
      final entry = app.open(artist(sc));
      await entry.load();
      final count = sc.requests;
      app.updateSettings(active: {'SC', 'YM'});
      await entry.load(mode: IdentityResolutionMode.missingOnly);
      expect(sc.requests, count);
      expect(ym.calls, ['identity', 'detail', 'page']);
      expect(entry.item.links.keys.toSet(), {'SC', 'YM'});
      await store.settled;
      app.dispose();
      final fresh = MatrixProvider('YM'), back = MatrixProvider('SC');
      final restart = Discovery(store, ids, [fresh, back]);
      await restart.restore();
      final other = restart.open(artist(fresh));
      await other.load();
      expect(other.key, entry.key);
      expect(fresh.requests + back.requests, 0);
      expect(other.rows(MusicKind.track), hasLength(2));
      restart.dispose();
    },
  );
  for (var mask = 0; mask < 16; mask++) {
    final active = {
      for (final (i, p) in platforms.indexed)
        if (mask & (1 << i) != 0) p,
    };
    test(
      'cache actions, track details and album tracklists under mask $mask',
      () async {
        final providers = [for (final p in platforms) LibraryProvider(p)];
        final app = setup(providers);
        addTearDown(app.dispose);
        app.updateSettings(active: active);
        for (final kind in [MusicKind.album, MusicKind.track]) {
          final item = MusicItem(
            kind: kind,
            name: 'Example',
            artists: ['Artist'],
            links: {
              for (final p in platforms)
                p: 'https://example.test/$p/${kind.name}',
            },
          );
          final entry = app.open(item);
          await entry.load();
          if (active.isNotEmpty) {
            expect(entry.snapshot, isNotNull);
            if (kind == MusicKind.album) {
              expect(entry.rows(MusicKind.track), isNotEmpty);
            }
          }
          final counts = [for (final p in providers) p.requests];
          await entry.load();
          await entry.load(mode: IdentityResolutionMode.missingOnly);
          expect([for (final p in providers) p.requests], counts);
          await entry.load(mode: IdentityResolutionMode.knownOnly);
          final refresh = [for (final p in providers) p.requests];
          for (final (i, p) in providers.indexed) {
            if (active.contains(p.platform)) {
              expect(refresh[i], greaterThan(counts[i]));
            }
          }
          final target = active.firstOrNull;
          if (target != null) {
            await entry.load(
              mode: IdentityResolutionMode.knownOnly,
              target: target,
            );
            for (final (i, p) in providers.indexed) {
              if (p.platform != target) expect(p.requests, refresh[i]);
            }
          }
          await entry.load(mode: IdentityResolutionMode.revalidate);
          for (final p in providers) {
            expect(
              p.calls.where((c) => c == 'identity').length,
              active.contains(p.platform)
                  ? (kind == MusicKind.album ? 1 : 2)
                  : 0,
            );
          }
          await app.clearCached(CacheSelection(dataCategories, item: item));
          expect(
            await app.repository.read(Collection.catalog, entry.key),
            isNull,
          );
          expect(app.enabled, active);
          for (final p in providers.where(
            (p) => !active.contains(p.platform),
          )) {
            expect(p.requests, 0);
            expect(p.calls, isEmpty);
          }
        }
      },
    );
  }

  test(
    'clearing pending search, detail and pagination fences their writes',
    () async {
      final p = LibraryProvider('SC');
      final app = setup([p]);
      addTearDown(app.dispose);
      app.updateSettings(active: {'SC'});
      p.pendingSearch = Completer();
      app.submit('Artist');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await app.clearCached(const CacheSelection({CacheCategory.search}));
      p.pendingSearch!.complete(ProviderResult([p.profile]));
      await Future<void>.delayed(Duration.zero);
      expect(app.searchRows, isEmpty);
      p.pendingSearch = null;
      app.submit('Artist');
      await waitForSearch(app);
      expect(p.calls, ['search', 'search']);

      p.pendingDetail = Completer();
      final entry = app.open(artist(p));
      final old = entry.load();
      await Future<void>.delayed(Duration.zero);
      expect(p.calls.last, 'detail');
      await app.clearCached(CacheSelection(dataCategories, item: entry.item));
      p.pendingDetail!.complete(p.page(2));
      await old;
      expect(entry.snapshot, isNull);
      expect(await app.repository.read(Collection.catalog, entry.key), isNull);
      p.pendingDetail = null;
      await entry.load();
      p.pendingPage = Completer();
      final more = entry.load(more: true);
      await Future<void>.delayed(Duration.zero);
      expect(p.calls.last, 'page');
      await app.clearCached(CacheSelection(dataCategories, item: entry.item));
      p.pendingPage!.complete(p.page(3));
      await more;
      expect(entry.snapshot, isNull);
      expect(await app.repository.read(Collection.catalog, entry.key), isNull);
      expect(await (app.identityStore as ManagedCacheStore).entries(), isEmpty);
      expect(await app.repository.list(Collection.history), isNotEmpty);
      expect(await app.repository.list(Collection.recent), isNotEmpty);
    },
  );

  test(
    'selected, negative, provider and expired deletion survive file-store restart',
    () async {
      final dir = await Directory.systemTemp.createTemp('goal4-test-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/catalog.json';
      final identities = FileIdentityCacheStore('${dir.path}/identities.json');
      final store = LocalRepository.file(path);
      final p = MatrixProvider('SC'),
          ym = MatrixProvider('YM')..identityAbsent = true;
      final app = Discovery(store, identities, [p, ym]);
      app.updateSettings(active: {'SC', 'YM'});
      final entry = app.open(artist(p));
      await entry.load();
      await store.settled;
      final negative =
          (await store.read(Collection.catalog, entry.key))!['negative_until']
              as Map;
      expect(negative, isNotEmpty);
      ym.identityAbsent = false;
      await app.clearCached(
        const CacheSelection({CacheCategory.negative}, provider: 'YM'),
      );
      await entry.load();
      expect(entry.item.links.keys, contains('YM'));
      await store.write(Collection.entity, 'unrelated', {
        'links': {'Spotify': 'https://example.test/other'},
        'saved_ms': DateTime.now().millisecondsSinceEpoch,
      });
      await store.write(Collection.entity, 'expired', {
        'links': {'SC': 'https://example.test/old'},
        'saved_ms': 1,
      });
      await app.clearCached(
        const CacheSelection({CacheCategory.metadata}, expiredOnly: true),
      );
      expect(await store.read(Collection.entity, 'expired'), isNull);
      await app.clearCached(CacheSelection(dataCategories, provider: 'SC'));
      app.dispose();
      final restarted = LocalRepository.file(path);
      expect(await restarted.read(Collection.entity, 'unrelated'), isNotNull);
      final retained = await restarted.read(Collection.catalog, entry.key);
      expect(retained!['snapshot']['item']['links'].keys, ['YM']);
      expect(
        (await restarted.read(Collection.settings, 'providers'))!['enabled'],
        containsAll(['SC', 'YM']),
      );
      expect(
        (await restarted.list(Collection.recent)).single['name'],
        'Artist',
      );
    },
  );

  test(
    'bounded session retains at most 128 search entries and 150 events',
    () async {
      final p = MatrixProvider('SC');
      final app = setup([p]);
      addTearDown(app.dispose);
      app.updateSettings(active: {'SC'});
      final before = ProcessInfo.currentRss;
      final timer = Stopwatch()..start();
      for (var i = 0; i < 160; i++) {
        app.submit('query-$i');
        await waitForSearch(app);
      }
      final counts = await app.cacheUsage();
      expect(counts[CacheCategory.search]!.entries, 128);
      expect(app.diagnostics.length, 150);
      expect(app.history.length, 30);
      expect(p.requests, 160);
      debugPrint(
        jsonEncode({
          'stress_queries': 160,
          'requests': p.requests,
          'elapsed_ms': timer.elapsedMilliseconds,
          'rss_start': before,
          'rss_end': ProcessInfo.currentRss,
          'search_entries': counts[CacheCategory.search]!.entries,
        }),
      );
    },
  );
}
