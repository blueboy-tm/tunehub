import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'identity_catalog_test.dart' show PageMock, selected, track, root;

void main() {
  test(
    'complete credited release slots provide proof beyond the flat track preview',
    () async {
      final a = root('SC', 'artists', 'a'), b = root('Spotify', 'artists', 'b');
      SourceDetail release(Hit artist) => SourceDetail(
        artist,
        children: [
          root(
            artist.platform,
            'albums',
            'r',
            title: 'Release',
            artists: ['Artist'],
          ).copyWith(
            releaseTracks: [
              track(artist.platform, 'one', 'First'),
              track(artist.platform, 'two', 'Second'),
            ],
          ),
        ],
      );
      final engine = UnifiedMusicSearch(
        providers: [
          PageMock('SC', {a.url: release(a)}),
          PageMock('Spotify', {b.url: release(b)}, candidates: [b]),
        ],
      );
      addTearDown(engine.close);
      final result = await engine.resolveIdentity(selected(a));
      expect(result.links, {'SC': a.url, 'Spotify': b.url});
      expect(
        result.pages.singleWhere((page) => page.root.url == b.url).sharedWorks,
        containsAll(['first', 'second']),
      );
    },
  );

  test(
    'syndicated guest-only recordings cannot prove two same-name artist pages',
    () async {
      final a = root('SC', 'artists', 'a'), b = root('Spotify', 'artists', 'b');
      SourceDetail compilation(Hit artist) => SourceDetail(
        artist,
        children: [
          for (final title in ['Guest song one', 'Guest song two'])
            track(
              artist.platform,
              title,
              title,
            ).copyWith(artists: ['Other musician']),
        ],
      );
      final engine = UnifiedMusicSearch(
        providers: [
          PageMock('SC', {a.url: compilation(a)}),
          PageMock('Spotify', {b.url: compilation(b)}, candidates: [b]),
        ],
      );
      addTearDown(engine.close);
      final result = await engine.resolveIdentity(selected(a));
      expect(result.links, {'SC': a.url});
      expect(
        result.unresolved['Spotify']!.single['reason'],
        'insufficient_page_evidence',
      );
    },
  );

  test(
    'an invalid selected URL gets one ordinary missing-identity search',
    () async {
      final seed = track('Spotify', 'seed', 'Song'),
          wrong = track('SC', 'stale', 'Other'),
          correct = track('SC', 'correct', 'Song');
      final spotify = PageMock('Spotify', {seed.url: SourceDetail(seed)});
      final sc = PageMock(
        'SC',
        {wrong.url: SourceDetail(wrong), correct.url: SourceDetail(correct)},
        candidates: [correct],
      );
      final engine = UnifiedMusicSearch(providers: [spotify, sc]);
      addTearDown(engine.close);
      final result = await engine.resolveIdentity(
        MusicItem(
          kind: MusicKind.track,
          name: seed.title,
          artists: seed.artists,
          links: {'Spotify': seed.url, 'SC': wrong.url},
        ),
        searchKnownProviders: false,
      );
      expect(result.links, {'Spotify': seed.url, 'SC': correct.url});
      expect(sc.queries, [MusicKind.track]);
      expect(sc.fetched, [wrong.url, correct.url]);
      expect(spotify.queries, isEmpty);
    },
  );

  test(
    'direct playlist retains a tentative cover in its observed slot',
    () async {
      final album = root(
        'SC',
        'albums',
        'list',
        title: 'Dummy',
        artists: ['List owner'],
      ).copyWith(rawReleaseType: 'playlist');
      final first = track(
        'SC',
        'one',
        'Mysterons (slowed + reverb)',
      ).copyWith(tentative: true);
      final second = track('SC', 'two', 'Wandering Star (Remix)');
      final engine = UnifiedMusicSearch(
        providers: [
          PageMock('SC', {
            album.url: SourceDetail(album, children: [first, second]),
          }),
        ],
      );
      final release = await engine.resolveIdentity(selected(album));
      final catalog = await engine.fetchAlbumTracks(release);
      expect(catalog.tracks.map((item) => item.name), [
        first.title,
        second.title,
      ]);
      expect(catalog.tracks.first.source['candidate'], true);
      engine.close();
    },
  );
  test(
    'selected YouTube video keeps exact ID when detail credits use the uploader label',
    () async {
      const url = 'https://www.youtube.com/watch?v=iTxOKsyZ0Lw';
      const hit = Hit(
        kind: 'tracks',
        platform: 'Y',
        id: 'iTxOKsyZ0Lw',
        url: url,
        title: "The Chemical Brothers - Block Rockin' Beats",
        artists: ['ChemicalBrothersVEVO'],
      );
      final engine = UnifiedMusicSearch(
        providers: [
          PageMock('Y', {url: const SourceDetail(hit)}),
        ],
      );
      final result = await engine.resolveIdentity(
        MusicItem(
          kind: MusicKind.track,
          name: "Block Rockin' Beats",
          artists: ['The Chemical Brothers'],
          links: {'Y': url},
        ),
      );
      expect(result.links, {'Y': url});
      final other = await engine.resolveIdentity(
        MusicItem(
          kind: MusicKind.track,
          name: 'Other recording',
          artists: ['The Chemical Brothers'],
          links: {'Y': url},
        ),
      );
      expect(other.links, isEmpty);
      engine.close();
    },
  );
  test(
    'two concurrent missing sources cannot join through a seed with no ISRC',
    () async {
      final source = track('YM', 'seed', 'Song');
      final a = track('Spotify', 'a', 'Song').copyWith(isrc: 'CODE-A');
      final b = track('SC', 'b', 'Song').copyWith(isrc: 'CODE-B');
      for (final order in [
        [a, b],
        [b, a],
      ]) {
        final engine = UnifiedMusicSearch(
          providers: [
            PageMock('YM', {source.url: SourceDetail(source)}),
            for (final h in order)
              PageMock(h.platform, {h.url: SourceDetail(h)}, candidates: [h]),
          ],
        );
        try {
          final identity = await engine.resolveIdentity(selected(source));
          expect(identity.links, {'YM': source.url});
          for (final p in ['Spotify', 'SC']) {
            expect(
              identity.unresolved[p]!.single['reason'],
              'conflicting_candidate_isrcs',
            );
          }
        } finally {
          engine.close();
        }
      }
    },
  );

  test(
    'same-title playlists, longer and reordered editions need separate release identities',
    () async {
      final album = root(
        'Spotify',
        'albums',
        'a',
        title: 'Release',
        artists: ['Artist'],
      ).copyWith(rawReleaseType: 'album');
      for (final variant in ['playlist', 'longer', 'reordered']) {
        final other = root(
          'SC',
          'albums',
          'b',
          title: 'Release',
          artists: ['Artist'],
        ).copyWith(
          rawReleaseType: variant == 'playlist' ? 'playlist' : 'album',
        );
        SourceDetail detail(Hit h, List<String> songs) => SourceDetail(
          h,
          children: [
            for (final (i, name) in songs.indexed)
              track(h.platform, '$i', name),
          ],
        );
        final engine = UnifiedMusicSearch(
          providers: [
            PageMock('Spotify', {
              album.url: detail(album, ['First', 'Second']),
            }),
            PageMock(
              'SC',
              {
                other.url: detail(other, switch (variant) {
                  'longer' => ['First', 'Second', 'Third'],
                  'reordered' => ['Second', 'First'],
                  _ => ['First', 'Second'],
                }),
              },
              candidates: [other],
            ),
          ],
        );
        try {
          final identity = await engine.resolveIdentity(selected(album));
          expect(identity.links, {'Spotify': album.url}, reason: variant);
        } finally {
          engine.close();
        }
      }
    },
  );
}
