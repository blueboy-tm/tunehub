import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_core/src/infrastructure/network/request_telemetry.dart';
import 'package:tunehub_core/tunehub_core.dart';

class MatrixProvider
    implements IncrementalDetailProvider, IdentitySearchProvider {
  @override
  final String platform;
  final calls = <String>[];
  int requests = 0;
  bool offline = false;
  bool identityAbsent = false;
  bool searchAbsent = false;
  Completer<ProviderResult>? pendingSearch;
  Completer<SourceDetail>? pendingDetail;
  MatrixProvider(this.platform);

  Hit get profile => Hit(
    kind: 'artists',
    platform: platform,
    id: '$platform-profile',
    title: 'Artist',
    url: 'https://example.test/$platform/profile',
  );

  void operation(String type) {
    calls.add(type);
    RequestTelemetry.request();
    requests++;
  }

  @override
  Future<ProviderResult> search(String query, {int limit = 10}) async {
    operation('search');
    return pendingSearch?.future ??
        ProviderResult(searchAbsent ? [] : [profile]);
  }

  @override
  Future<ProviderResult> searchIdentity(
    MusicKind kind,
    String query, {
    int limit = 10,
  }) async {
    operation('identity');
    return ProviderResult(identityAbsent ? [] : [profile]);
  }

  SourceDetail page(int count) => SourceDetail(
    profile,
    children: [
      for (var i = 0; i < count; i++)
        Hit(
          kind: 'tracks',
          platform: platform,
          id: '$platform-$i',
          title: 'Work $i',
          artists: const ['Artist'],
          durationMs: 125000 + 10000 * i,
          url: 'https://example.test/$platform/work/$i',
        ),
    ],
  );

  @override
  Future<SourceDetail> fetchDetail(
    MusicItem item,
    String url,
    DetailOptions options,
  ) async {
    operation('detail');
    if (offline) throw StateError('Fixture unavailable');
    return pendingDetail?.future ?? page(2);
  }

  @override
  Future<SourceDetail> extendDetail(
    MusicItem item,
    String url,
    DetailOptions options,
    SourceDetail previous,
  ) async {
    operation('page');
    return page(options.trackLimit > 100 ? 3 : 2);
  }

  @override
  void close() {}
}

Discovery setup(
  List<MatrixProvider> providers, [
  LocalRepository? repository,
]) => Discovery(
  repository ?? LocalRepository(MemoryIdentityCacheStore()),
  MemoryIdentityCacheStore(),
  providers,
  debounce: Duration.zero,
);

Future<void> waitForSearch(Discovery app) async {
  for (var i = 0; i < 100 && app.searching; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(app.searching, isFalse);
}

void main() {
  for (var mask = 0; mask < 16; mask++) {
    final active = {
      for (final (i, p) in platforms.indexed)
        if (mask & (1 << i) != 0) p,
    };
    test(
      'policy ${active.join('+').isEmpty ? 'none' : active.join('+')}',
      () async {
        final providers = platforms.map(MatrixProvider.new).toList();
        final store = LocalRepository(MemoryIdentityCacheStore());
        final app = setup(providers, store);
        addTearDown(app.dispose);
        app.updateSettings(active: active, order: ['SC', 'Spotify']);
        expect(app.priority, ['SC', 'Spotify', 'YM', 'Y']);
        final seed = providers.firstWhere(
          (p) => active.contains('Y')
              ? p.platform == 'Y'
              : active.contains(p.platform),
          orElse: () => providers.first,
        );
        final item = MusicItem(
          kind: MusicKind.artist,
          name: 'Artist',
          links: {seed.platform: seed.profile.url},
        );
        app.submit('Artist');
        await waitForSearch(app);
        expect(app.search?.providers.keys.toSet() ?? <String>{}, active);
        final entry = app.open(item);
        await entry.load();
        if (active.isEmpty) {
          expect(entry.snapshot, isNull);
          await entry.load(more: true);
          await entry.load(force: true);
          await entry.load(force: true, target: 'SC');
          for (final provider in providers) {
            expect(provider.calls, isEmpty);
            expect(provider.requests, 0);
          }
          return;
        }

        expect(entry.item.links.keys.toSet(), active);
        expect(entry.rows(MusicKind.track), hasLength(2));
        final initial = {for (final p in providers) p.platform: p.calls.length};
        await entry.load();
        expect({
          for (final p in providers) p.platform: p.calls.length,
        }, initial);
        await store.write(Collection.settings, 'barrier', {});
        final warmProviders = platforms.map(MatrixProvider.new).toList();
        final warm = setup(warmProviders, store);
        addTearDown(warm.dispose);
        warm.updateSettings(active: active);
        final restored = warm.open(item);
        await restored.load();
        expect(restored.item.links.keys.toSet(), active);
        expect(restored.rows(MusicKind.track), hasLength(2));
        expect(
          warmProviders.map((provider) => provider.requests),
          everyElement(0),
        );

        await entry.load(more: true);
        expect(entry.rows(MusicKind.track), hasLength(3));
        seed.offline = true;
        await entry.load(force: true);
        expect(entry.retryableProviders, contains(seed.platform));
        seed.offline = false;
        await entry.load(force: true, target: seed.platform);
        expect(entry.retryableProviders, isNot(contains(seed.platform)));
        expect(entry.item.links.keys.toSet(), active);

        for (final provider in providers) {
          final expected = active.contains(provider.platform)
              ? [
                  'search',
                  if (provider != seed) 'identity',
                  'detail',
                  'page',
                  'page',
                  'detail',
                  if (provider != seed) 'page',
                  if (provider == seed) ...['detail', 'page'],
                ]
              : <String>[];
          expect(provider.calls, expected, reason: provider.platform);
          expect(provider.requests, expected.length, reason: provider.platform);
        }
      },
    );
  }

  test(
    'negative lookup is scoped to provider set and different evidence can resolve later',
    () async {
      final sc = MatrixProvider('SC');
      final ym = MatrixProvider('YM')..identityAbsent = true;
      final sp = MatrixProvider('Spotify');
      final app = setup([sc, ym, sp]);
      addTearDown(app.dispose);
      app.updateSettings(active: {'SC', 'YM'});
      final entry = app.open(
        MusicItem(
          kind: MusicKind.artist,
          name: 'Artist',
          links: {'SC': sc.profile.url},
        ),
      );
      await entry.load();
      expect(entry.item.links.keys, ['SC']);
      expect(ym.calls, ['identity']);
      ym.identityAbsent = false;
      app.updateSettings(active: {'SC', 'YM', 'Spotify'});
      await entry.load();
      expect(entry.item.links.keys.toSet(), {'YM', 'Spotify', 'SC'});
      expect(ym.calls, ['identity', 'identity', 'detail', 'page']);
    },
  );

  test(
    'legacy incomplete cached policy retries without its provider-only negative',
    () async {
      final store = LocalRepository(MemoryIdentityCacheStore());
      final sc = MatrixProvider('SC');
      final ym = MatrixProvider('YM')..identityAbsent = true;
      final original = setup([sc, ym], store);
      original.updateSettings(active: {'SC', 'YM'});
      final item = MusicItem(
        kind: MusicKind.artist,
        name: 'Artist',
        links: {'SC': sc.profile.url},
      );
      final entry = original.open(item);
      await entry.load();
      await store.write(Collection.settings, 'barrier', {});
      final disk = (await store.read(Collection.catalog, entry.key))!;
      await store.write(
        Collection.catalog,
        entry.key,
        {
          ...disk,
          'negative_until': {
            'YM': DateTime.now()
                .add(const Duration(minutes: 5))
                .millisecondsSinceEpoch,
          },
        }..remove('policy_schema'),
      );
      original.dispose();
      final activeYm = MatrixProvider('YM');
      final restored = setup([MatrixProvider('SC'), activeYm], store);
      addTearDown(restored.dispose);
      restored.updateSettings(active: {'SC', 'YM'});
      final fresh = restored.open(item);
      await fresh.load();
      expect(fresh.item.links.keys.toSet(), {'SC', 'YM'});
      expect(activeYm.calls, ['identity', 'detail', 'page']);
    },
  );

  test('late detail from an old policy cannot replace current data', () async {
    final sc = MatrixProvider('SC')..pendingDetail = Completer<SourceDetail>();
    final ym = MatrixProvider('YM');
    final app = setup([sc, ym]);
    addTearDown(app.dispose);
    app.updateSettings(active: {'SC'});
    final entry = app.open(
      MusicItem(
        kind: MusicKind.artist,
        name: 'Artist',
        links: {'SC': sc.profile.url, 'YM': ym.profile.url},
      ),
    );
    final old = entry.load();
    await Future<void>.delayed(Duration.zero);
    expect(sc.calls, ['detail']);
    app.updateSettings(active: {'YM'});
    await entry.load();
    sc.pendingDetail!.complete(sc.page(2));
    await old;
    expect((entry.snapshot!['sources'] as Map).keys, ['YM:YM-profile']);
    expect(sc.calls, ['detail']);
    expect(ym.calls, ['detail', 'page']);
  });

  test(
    'policy transition clears old search and discards in-flight responses',
    () async {
      final sc = MatrixProvider('SC');
      final ym = MatrixProvider('YM');
      final pending = Completer<ProviderResult>();
      sc.pendingSearch = pending;
      final app = setup([sc, ym]);
      addTearDown(app.dispose);
      app.updateSettings(active: {'SC'});
      app.submit('Artist');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(sc.calls, ['search']);
      app.updateSettings(active: {'YM'});
      expect(app.searchRows, isEmpty);
      await waitForSearch(app);
      pending.complete(ProviderResult([sc.profile]));
      await Future<void>.delayed(Duration.zero);
      expect(app.searchRows.single.links.keys, ['YM']);
      expect(sc.calls, ['search']);
      expect(ym.calls, ['search']);
    },
  );
}
