import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_core/tunehub_core.dart';

import 'provider_matrix_test.dart' show MatrixProvider, setup, waitForSearch;

class RecordingProvider extends MatrixProvider {
  RecordingProvider(super.platform);

  Hit get recording {
    final url = switch (platform) {
      'YM' => 'https://music.youtube.com/watch?v=abcdefghijk',
      'Y' => 'https://www.youtube.com/watch?v=abcdefghijk',
      _ => 'https://example.test/recording',
    };
    return Hit(
      kind: 'tracks',
      platform: platform,
      id: platform == 'Spotify' ? 'recording' : 'abcdefghijk',
      title: 'Moonless',
      url: url,
      artists: ['Artist'],
      durationMs: 193000,
      youtubeId: platform == 'Spotify' ? '' : 'abcdefghijk',
    );
  }

  @override
  SourceDetail page(int count) => SourceDetail(profile, children: [recording]);

  @override
  Future<ProviderResult> search(String query, {int limit = 10}) async {
    operation('search');
    return ProviderResult(searchAbsent ? [] : [recording]);
  }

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
    expect(url, recording.url);
    return SourceDetail(recording);
  }

  @override
  Future<ProviderResult> searchIdentity(
    MusicKind kind,
    String query, {
    int limit = 10,
  }) async {
    if (kind == MusicKind.artist) {
      return super.searchIdentity(kind, query, limit: limit);
    }
    operation('identity');
    return ProviderResult([recording]);
  }
}

MusicItem _selection(
  Hit hit, {
  Map<String, String>? links,
  MusicKind kind = MusicKind.track,
}) => MusicItem(
  kind: kind,
  name: hit.title,
  artists: hit.artists,
  links: links ?? {hit.platform: hit.url},
);

ResolvedIdentity _observedIdentity(
  MusicItem selection,
  List<(Hit, String)> roots, {
  Set<String> inferred = const {},
  Json unresolved = const {},
}) => ResolvedIdentity(
  selection,
  [
    for (final (hit, evidence) in roots)
      ResolvedPage(SourceDetail(hit), evidence),
  ],
  {
    for (final (hit, _) in roots)
      if (!inferred.contains(hit.platform))
        hit.platform: {
          'attempts': [
            {'url': hit.url, 'status': 'fetched', 'id': hit.id},
          ],
        },
  },
  Map<String, List<Json>>.from(unresolved),
  0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'verified track relationship projects onto a Y-only artist row after restart',
    () async {
      final youtube = RecordingProvider('Y');
      final music = RecordingProvider('YM');
      final spotify = RecordingProvider('Spotify');
      final store = LocalRepository(MemoryIdentityCacheStore());
      final app = setup([youtube, music, spotify], store);
      addTearDown(app.dispose);
      app.updateSettings(active: {'Y'});
      final profile = app.open(
        MusicItem(
          kind: MusicKind.artist,
          name: youtube.profile.title,
          links: {'Y': youtube.profile.url},
        ),
      );
      await profile.load(mode: IdentityResolutionMode.knownOnly);
      final catalogRow = profile.rows(MusicKind.track).single;
      expect(catalogRow.links, {'Y': youtube.recording.url});
      expect(music.requests + spotify.requests, 0);

      app.updateSettings(active: {'Y', 'YM', 'Spotify'});
      expect(profile.rows(MusicKind.track).single.links, {
        'Y': youtube.recording.url,
      });
      final track = app.open(
        MusicItem(
          kind: MusicKind.track,
          name: music.recording.title,
          artists: music.recording.artists,
          links: {'YM': music.recording.url},
        ),
      );
      await track.load(mode: IdentityResolutionMode.missingOnly);
      final all = {
        'Y': youtube.recording.url,
        'YM': music.recording.url,
        'Spotify': spotify.recording.url,
      };
      expect(track.item.links, all);
      expect(app.projectItem(track.item)?.links, all);
      final requests = youtube.requests + music.requests + spotify.requests;
      expect(profile.rows(MusicKind.track).single.links, all);
      await store.settled;
      final restored = setup([youtube, music, spotify], store);
      addTearDown(restored.dispose);
      await restored.restore();
      restored.updateSettings(active: {'Y', 'YM', 'Spotify'});
      final projected = [
        app.projectItem(catalogRow)?.links,
        restored.projectItem(catalogRow)?.links,
      ];
      expect(
        projected,
        [all, all],
        reason:
            'Both canonical indexes must discover the proven group from its directly fetched Y URL.',
      );
      expect(
        restored.projectItem(catalogRow)!.source['link_provenance']['Y'],
        'shared_youtube_resource',
      );
      expect(youtube.requests + music.requests + spotify.requests, requests);
    },
  );

  test(
    'Y-seeded track resolves and restores from every native member',
    () async {
      final youtube = RecordingProvider('Y');
      final music = RecordingProvider('YM')..searchAbsent = true;
      final spotify = RecordingProvider('Spotify')..searchAbsent = true;
      final dir = await Directory.systemTemp.createTemp(
        'canonical-track-restart-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/catalog.json';
      final store = LocalRepository.file(path);
      final app = setup([youtube, music, spotify], store);
      addTearDown(app.dispose);
      app.submit(youtube.recording.title);
      await waitForSearch(app);
      expect(app.searchRows.single.links, {'Y': youtube.recording.url});
      final entry = app.entryFor(_selection(youtube.recording));
      await entry.load(mode: IdentityResolutionMode.knownOnly);
      await entry.load(mode: IdentityResolutionMode.missingOnly);
      await store.settled;
      final all = {
        for (final provider in [youtube, music, spotify])
          provider.platform: provider.recording.url,
      };
      expect(entry.item.links, all);
      expect(app.searchRows.single.links, all);
      expect(youtube.calls, ['search', 'detail']);
      expect(music.calls, ['search', 'identity', 'detail']);
      expect(spotify.calls, ['search', 'identity', 'detail']);
      final saved = await store.detail(entry.key);
      final sample = saved!['source_samples'][music.recording.url];
      expect(sample['proven'], false);
      expect(sample['identity_evidence'], 'shared_youtube_resource');
      expect(sample['shared_with'], youtube.recording.url);

      final restored = setup([
        youtube,
        music,
        spotify,
      ], LocalRepository.file(path));
      addTearDown(restored.dispose);
      await restored.restore();
      final rows = [
        for (final provider in [youtube, music, spotify])
          _selection(provider.recording),
      ];
      restored.updateSettings(active: {'YM'});
      expect(restored.projectItem(rows.first)!.links, {'YM': all['YM']});
      restored.updateSettings(active: {'Y', 'YM', 'Spotify'});
      for (final row in rows) {
        final item = restored.projectItem(row)!;
        expect(item.links, all);
        expect(item.source['link_provenance']['YM'], 'shared_youtube_resource');
      }
      expect(
        restored
            .visible(MusicKind.track, rows.map((row) => row.toJson()).toList())
            .single
            .links,
        all,
      );
      expect(youtube.calls, ['search', 'detail']);
      expect(music.calls, ['search', 'identity', 'detail']);
      expect(spotify.calls, ['search', 'identity', 'detail']);
      await restored.repository.settled;
    },
  );

  test(
    'shared track admission requires observed pages, exact native IDs and compatible ISRCs',
    () {
      final music = RecordingProvider('YM').recording;
      final youtube = RecordingProvider('Y').recording;
      final spotify = RecordingProvider('Spotify').recording;
      for (final (peer, shared, inferred) in [
        (music, youtube, {'Y'}),
        (music, youtube, {'YM'}),
        (music, youtube.copyWith(id: 'lmnopqrstuv'), <String>{}),
        (
          music,
          youtube.copyWith(url: 'https://www.youtube.com/watch?v=lmnopqrstuv'),
          <String>{},
        ),
        (
          music.copyWith(isrc: 'TEST0000001'),
          youtube.copyWith(isrc: 'TEST0000002'),
          <String>{},
        ),
      ]) {
        final app = setup([], LocalRepository(MemoryIdentityCacheStore()));
        addTearDown(app.dispose);
        app.registerIdentity(
          _observedIdentity(_selection(peer), [
            (peer, 'selected_page'),
            (shared, 'shared_youtube_resource'),
            (spotify, 'recording_metadata'),
          ], inferred: inferred),
        );
        expect(app.projectItem(_selection(shared))!.links, {'Y': shared.url});
        expect(app.projectItem(_selection(spotify))!.links, {
          'YM': peer.url,
          'Spotify': spotify.url,
        });
      }
    },
  );

  test('shared channels and playlists cannot become canonical members', () {
    final app = setup([], LocalRepository(MemoryIdentityCacheStore()));
    addTearDown(app.dispose);
    for (final kind in [MusicKind.artist, MusicKind.album]) {
      Hit page(String provider) => Hit(
        kind: kind.plural,
        platform: provider,
        id: 'shared',
        title: 'Fixture',
        url: 'https://example.test/$provider/${kind.name}',
        youtubeId: 'shared',
      );
      final music = page('YM');
      final youtube = page('Y');
      final spotify = page('Spotify');
      app.registerIdentity(
        _observedIdentity(_selection(youtube, kind: kind), [
          (youtube, 'shared_youtube_resource'),
          (music, 'selected_page'),
          (
            spotify,
            kind == MusicKind.artist
                ? 'shared_catalog_works'
                : 'shared_tracklist',
          ),
        ]),
      );
      expect(app.projectItem(_selection(youtube, kind: kind))!.links, {
        'Y': youtube.url,
      });
      expect(app.projectItem(_selection(music, kind: kind))!.links, {
        'YM': music.url,
        'Spotify': spotify.url,
      });
    }
  });

  test(
    'contradicting a track removes its dependent shared member from the persisted group',
    () async {
      final music = RecordingProvider('YM').recording;
      final youtube = RecordingProvider('Y').recording;
      final spotify = RecordingProvider('Spotify').recording;
      final store = LocalRepository(MemoryIdentityCacheStore());
      final app = setup([], store);
      addTearDown(app.dispose);
      final selection = _selection(
        music,
        links: {'YM': music.url, 'Spotify': spotify.url},
      );
      app.registerIdentity(
        _observedIdentity(selection, [
          (music, 'selected_page'),
          (spotify, 'recording_metadata'),
          (youtube, 'shared_youtube_resource'),
        ]),
      );
      expect(app.projectItem(_selection(youtube))!.links.length, 3);
      app.forgetContradictions(
        _observedIdentity(
          selection,
          [(spotify, 'selected_page')],
          unresolved: {
            'YM': [
              {'url': music.url, 'reason': 'conflicting_isrc'},
            ],
          },
        ),
      );
      await store.settled;
      final restored = setup([], store);
      addTearDown(restored.dispose);
      await restored.restore();
      for (final session in [app, restored]) {
        expect(session.projectItem(_selection(youtube))!.links, {
          'Y': youtube.url,
        });
        expect(session.projectItem(_selection(spotify))!.links, {
          'Spotify': spotify.url,
        });
      }
    },
  );
}
