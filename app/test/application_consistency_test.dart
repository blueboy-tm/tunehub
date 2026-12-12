import 'dart:async';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'provider_matrix_test.dart' show MatrixProvider, setup, waitForSearch;

class EvidenceProvider extends MatrixProvider {
  EvidenceProvider(super.platform, {this.thin = false});
  final bool thin;
  @override
  Hit get profile => Hit(
    kind: 'artists',
    platform: platform,
    id: platform,
    title: 'Amir Tataloo',
    url: 'https://example.test/$platform/profile',
    profileUrl: 'https://example.test/$platform/profile',
  );
  @override
  SourceDetail page(int count) => SourceDetail(
    profile,
    children: [
      for (var i = 0; i < count; i++)
        Hit(
          kind: 'tracks',
          platform: platform,
          id: '$i',
          title: 'Work $i',
          artists: ['Amir Tataloo'],
          url: 'https://example.test/$platform/work/$i',
          durationMs: 180000 + i * 1000,
          artistIds: {profile.title: profile.id},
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
    return pendingDetail?.future ?? page(thin ? 1 : 3);
  }

  @override
  Future<ProviderResult> search(String query, {int limit = 10}) async {
    operation('search');
    return ProviderResult([profile, ...page(1).children]);
  }
}

class CatalogFixture extends EvidenceProvider {
  CatalogFixture(super.platform);
  Hit get release => Hit(
    kind: 'albums',
    platform: platform,
    id: 'release',
    url: 'https://example.test/$platform/release',
    title: 'Selected release',
    artists: [profile.title],
    rawReleaseType: 'album',
  );
  Hit get song => Hit(
    kind: 'tracks',
    platform: platform,
    id: 'song',
    url: 'https://example.test/$platform/song',
    title: 'Single (feat. Guest)',
    artists: [profile.title, 'Guest'],
    durationMs: 163000,
  );
  @override
  SourceDetail page(int count) =>
      SourceDetail(profile, children: [...super.page(count).children, release]);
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
    return item.kind == MusicKind.album
        ? SourceDetail(release, children: [song, profile])
        : SourceDetail(
            song,
            children: [
              profile,
              Hit(
                kind: 'artists',
                platform: platform,
                id: 'guest',
                title: 'Guest',
                url: 'https://example.test/$platform/guest',
              ),
            ],
          );
  }
}

MusicItem seed(EvidenceProvider p) => MusicItem(
  kind: MusicKind.artist,
  name: p.profile.title,
  links: {p.platform: p.profile.url},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'ordinary open uses expanded catalog proof that manual resolution otherwise finds',
    () async {
      final a = EvidenceProvider('SC', thin: true),
          b = EvidenceProvider('Spotify');
      final app = setup([a, b]);
      addTearDown(app.dispose);
      app.updateSettings(active: {'SC', 'Spotify'});
      final entry = app.open(seed(a));
      await entry.load();
      final normal = Map.of(entry.item.links);
      await entry.load(mode: IdentityResolutionMode.missingOnly);
      expect(entry.item.links.keys.toSet(), {'SC', 'Spotify'});
      expect(
        normal,
        entry.item.links,
        reason: 'normal open and manual recovery must agree',
      );
    },
  );

  test(
    'provider switch hides disabled-only catalog slots and projects links immediately',
    () async {
      final a = EvidenceProvider('SC'), b = EvidenceProvider('Spotify');
      final app = setup([a, b]);
      addTearDown(app.dispose);
      app.updateSettings(active: {'SC', 'Spotify'});
      final entry = app.open(seed(a));
      await entry.load();
      final before = b.requests;
      app.updateSettings(active: {'SC'});
      expect(
        entry.rows(MusicKind.track).expand((r) => r.links.keys),
        everyElement('SC'),
      );
      app.updateSettings(active: {});
      expect(entry.rows(MusicKind.track), isEmpty);
      expect(b.requests, before);
    },
  );

  test(
    'search reuses verified artist URLs and nested credits remain canonical after restart',
    () async {
      final store = LocalRepository(MemoryIdentityCacheStore());
      final a = EvidenceProvider('SC'), b = EvidenceProvider('Spotify');
      final app = setup([a, b], store);
      app.updateSettings(active: {'SC', 'Spotify'});
      final entry = app.open(seed(a));
      await entry.load();
      expect(entry.item.links.length, 2);
      await store.settled;
      app.dispose();
      final x = EvidenceProvider('SC'), y = EvidenceProvider('Spotify');
      final restored = setup([x, y], store);
      await restored.restore();
      addTearDown(restored.dispose);
      restored.submit('Tataloo');
      await waitForSearch(restored);
      final artists = restored.searchRows.where(
        (r) => r.kind == MusicKind.artist,
      );
      expect(artists, hasLength(1));
      expect(artists.single.links.keys.toSet(), {'SC', 'Spotify'});
      final album = restored.entryFor(
        MusicItem(kind: MusicKind.album, name: 'Album'),
      );
      album.snapshot = {
        'artists': [
          seed(x).toJson(),
          seed(y).toJson(),
          {
            'name': 'Amir Tataloo',
            'links': {'SC': 'https://example.test/sc/homonym'},
          },
        ],
      };
      expect(album.rows(MusicKind.artist), hasLength(2));
      expect(x.calls, ['search']);
      expect(y.calls, ['search']);
    },
  );

  test(
    'new high relevance profiles merge after bounded direct evidence, without opening details',
    () async {
      final x = EvidenceProvider('SC'), y = EvidenceProvider('Spotify');
      final pause = Completer<SourceDetail>();
      y.pendingDetail = pause;
      final app = setup([x, y]);
      addTearDown(app.dispose);
      app.updateSettings(active: {'SC', 'Spotify'});
      app.submit('Tataloo');
      await waitForSearch(app);
      expect(
        app.searchRows.where((r) => r.kind == MusicKind.artist),
        hasLength(2),
      );
      pause.complete(y.page(3));
      for (
        var i = 0;
        i < 80 &&
            app.searchRows.where((r) => r.kind == MusicKind.artist).length != 1;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(
        app.searchRows.where((r) => r.kind == MusicKind.artist),
        hasLength(1),
      );
      for (final p in [x, y]) {
        expect(p.calls, ['search', 'detail']);
      }
    },
  );

  for (var mask = 0; mask < 16; mask++) {
    test('cached artist credits and active URLs under policy $mask', () async {
      final providers = [for (final p in platforms) EvidenceProvider(p)];
      final app = setup(providers);
      addTearDown(app.dispose);
      final artist = app.open(
        seed(providers.firstWhere((p) => p.platform == 'SC')),
      );
      await artist.load();
      final album = app.entryFor(
        MusicItem(kind: MusicKind.album, name: 'Release'),
      );
      album.snapshot = {
        'artists': [for (final p in providers) seed(p).toJson()],
      };
      final counts = [for (final p in providers) p.requests];
      final active = {
        for (final (i, p) in platforms.indexed)
          if (mask & (1 << i) != 0) p,
      };
      app.updateSettings(active: active, order: platforms.reversed.toList());
      final rows = album.rows(MusicKind.artist);
      expect(rows.expand((r) => r.links.keys).toSet(), active);
      expect(rows.expand((r) => r.links.values).toSet(), {
        for (final p in providers)
          if (active.contains(p.platform)) p.profile.url,
      });
      expect(
        rows.where((r) => r.links.containsKey('SC')),
        hasLength(active.contains('SC') ? 1 : 0),
      );
      for (final row in rows) {
        expect(
          row.links.keys.toList(),
          platforms.reversed.where(row.links.containsKey).toList(),
        );
      }
      expect([for (final p in providers) p.requests], counts);
    });
  }
  test(
    'provider search cache survives disable, priority change and re-enable',
    () async {
      final a = MatrixProvider('SC'), b = MatrixProvider('Spotify');
      final app = setup([a, b]);
      addTearDown(app.dispose);
      app.updateSettings(active: {'SC'});
      app.submit('Artist');
      await waitForSearch(app);
      app.updateSettings(active: {'Spotify'});
      await waitForSearch(app);
      app.updateSettings(active: {'SC', 'Spotify'}, order: ['Spotify', 'SC']);
      await waitForSearch(app);
      expect(a.calls, ['search']);
      expect(b.calls, ['search']);
      expect(app.searchRows.expand((r) => r.links.keys).toSet(), {
        'SC',
        'Spotify',
      });
    },
  );
  test(
    'a saved inactive profile can prove an enabled identity without another request to it',
    () async {
      final a = EvidenceProvider('SC'), b = EvidenceProvider('Spotify');
      final store = LocalRepository(MemoryIdentityCacheStore());
      final app = setup([a, b], store);
      app.updateSettings(active: {'SC'});
      final entry = app.open(seed(a));
      await entry.load();
      await store.settled;
      app.dispose();
      final old = EvidenceProvider('SC'), fresh = EvidenceProvider('Spotify');
      final restored = setup([old, fresh], store);
      await restored.restore();
      addTearDown(restored.dispose);
      restored.updateSettings(active: {'Spotify'});
      final item = restored.open(seed(old));
      await item.load();
      expect(item.visibleItem?.links, {'Spotify': fresh.profile.url});
      expect(old.calls, isEmpty);
      expect(fresh.calls, ['identity', 'detail', 'page']);
    },
  );
  test(
    'changing policy during evidence retrieval discards the old component',
    () async {
      final a = EvidenceProvider('SC'), b = EvidenceProvider('Spotify');
      final gate = Completer<SourceDetail>();
      b.pendingDetail = gate;
      final app = setup([a, b]);
      addTearDown(app.dispose);
      app.updateSettings(active: {'SC', 'Spotify'});
      app.submit('Tataloo');
      await waitForSearch(app);
      final pending = app.enrichment;
      expect(b.calls, contains('detail'));
      app.updateSettings(active: {'SC'});
      gate.complete(b.page(3));
      await pending;
      await waitForSearch(app);
      expect(app.searchRows.expand((r) => r.links.keys), everyElement('SC'));
      expect(
        app.diagnostics.where((e) => e['stage'] == 'search_identity_evidence'),
        isEmpty,
      );
      expect(a.calls, ['search', 'detail']);
      expect(b.calls, ['search', 'detail']);
    },
  );
  test(
    'identity clear also evicts a visible credit whose disk record has been evicted',
    () async {
      final store = MemoryIdentityCacheStore(),
          a = EvidenceProvider('SC'),
          b = EvidenceProvider('Spotify');
      final repo = LocalRepository(store),
          app = setup([a, b], LocalRepository(store));
      addTearDown(app.dispose);
      app.updateSettings(active: {'Spotify', 'SC'});
      final artist = app.open(seed(a));
      await artist.load();
      await app.repository.settled;
      final album = app.entryFor(
        MusicItem(kind: MusicKind.album, name: 'Release'),
      );
      album.snapshot = {
        'artists': [seed(a).toJson(), seed(b).toJson()],
      };
      expect(album.rows(MusicKind.artist), hasLength(1));
      await repo.editCache(
        (rows) => rows.removeWhere((k, _) => k.startsWith('v1:verified:')),
      );
      await app.clearCached(const CacheSelection({CacheCategory.identity}));
      expect(album.rows(MusicKind.artist), hasLength(2));
    },
  );
  for (final order in [
    ['Spotify', 'SC'],
    ['SC', 'Spotify'],
  ]) {
    test(
      'search and artist → release → recording reuse verified credit IDs in ${order.first}-first order',
      () async {
        final first = CatalogFixture(order.first),
            second = CatalogFixture(order.last);
        final app = setup([first, second]);
        addTearDown(app.dispose);
        app.updateSettings(active: order.toSet(), order: order);
        app.submit('Tataloo');
        await waitForSearch(app);
        await app.enrichment;
        final selected = app.searchRows
            .where((r) => r.kind == MusicKind.artist)
            .single;
        final artist = app.open(selected);
        await artist.load();
        final album = app.open(artist.rows(MusicKind.album).single);
        await album.load();
        final recording = app.open(album.rows(MusicKind.track).single);
        await recording.load();
        final primary = recording
            .rows(MusicKind.artist)
            .where((a) => a.name == first.profile.title)
            .single;
        expect(primary.links, {
          first.platform: first.profile.url,
          second.platform: second.profile.url,
        });
        expect(primary.source['canonical_id'], selected.source['canonical_id']);
        expect(
          album.rows(MusicKind.artist).single.source['canonical_id'],
          primary.source['canonical_id'],
        );
        // Two same-name guest credits have no independent evidence to link them.
        final guests = recording
            .rows(MusicKind.artist)
            .where((a) => a.name == 'Guest');
        expect(guests, hasLength(2));
        expect(
          guests.map((r) => r.source['credit_role']),
          everyElement('featured'),
        );
        final counts = [first.requests, second.requests];
        expect(app.open(primary), same(artist));
        await artist.load();
        expect([first.requests, second.requests], counts);
      },
    );
  }
  test(
    'revalidating a contradicted provider page removes obsolete canonical links after restart',
    () async {
      final a = EvidenceProvider('SC'), b = EvidenceProvider('Spotify');
      final repository = LocalRepository(MemoryIdentityCacheStore());
      final app = setup([a, b], repository);
      app.updateSettings(active: {'SC', 'Spotify'});
      final entry = app.open(seed(a));
      await entry.load();
      expect(entry.visibleItem!.links, containsPair('Spotify', b.profile.url));
      b.pendingDetail = Completer()
        ..complete(SourceDetail(b.profile.copyWith(title: 'Different person')));
      await entry.load(mode: IdentityResolutionMode.revalidate);
      expect(entry.visibleItem!.links, {'SC': a.profile.url});
      await repository.settled;
      app.dispose();
      final restored = setup([a, b], repository);
      await restored.restore();
      addTearDown(restored.dispose);
      expect(restored.projectItem(seed(a))!.links, {'SC': a.profile.url});
    },
  );
}
