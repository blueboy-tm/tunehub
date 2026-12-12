import 'package:test/test.dart';
import 'dart:convert';
import 'dart:io';
import 'package:tunehub_core/src/infrastructure/providers/providers.dart'
    show parseSpotifyArtwork;
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  const spotify = 'https://open.spotify.com/artist/one';
  const cloud = 'https://soundcloud.com/one';
  const small = 'https://example.test/small.jpg';
  const large = 'https://example.test/large.jpg';
  Json image(
    String url,
    int n, {
    String? page,
    String role = 'artistProfile',
  }) => {
    'url': url,
    'width': n,
    'height': n,
    'role': role,
    if (page != null) 'entity_url': page,
  };

  test(
    'detail and row quality floors outrank provider priority',
    () {
      final item = MusicItem(
        kind: MusicKind.artist,
        name: 'Artist',
        links: {'Spotify': spotify, 'SC': cloud},
        source: {
          'artwork': {
            'Spotify': [image(small, 96, page: spotify)],
            'SC': [image(large, 640, page: cloud)],
          },
        },
      );
      for (final order in [
        ['Spotify', 'SC'],
        ['SC', 'Spotify'],
      ]) {
        expect(
          selectArtwork(
            item,
            order,
            order.toSet(),
            320,
            ArtworkContext.detail,
          ).first['url'],
          large,
        );
        expect(
          selectArtwork(
            item,
            order,
            order.toSet(),
            88,
            ArtworkContext.thumbnail,
          ).first['url'],
          large,
        );
      }
      expect(
        selectArtwork(
          item,
          ['SC', 'Spotify'],
          {'Spotify'},
          320,
          ArtworkContext.detail,
        ).single['url'],
        small,
      );
    },
  );

  test('row source and crop-aware decode targets are independent', () {
    expect(artworkSourceTarget(44, 1, ArtworkContext.thumbnail), 256);
    expect(artworkSourceTarget(44, 4, ArtworkContext.thumbnail), 512);
    expect(artworkDecodeBounds(44, 1, ArtworkContext.thumbnail,
        {'width': 640, 'height': 640}), (128, 128));
    expect(artworkDecodeBounds(44, 1, ArtworkContext.thumbnail,
        {'width': 640, 'height': 360}), (228, 128));
    expect(artworkDecodeBounds(44, 1, ArtworkContext.thumbnail, null),
        (256, 256));
    expect(artworkDecodeBounds(86, 1, ArtworkContext.gallery, null),
        (2048, 2048));
  });

  test('adequate row sources win without an original-sized download', () {
    final item = MusicItem(
      kind: MusicKind.album,
      name: 'Release',
      links: {'Spotify': spotify},
      source: {'artwork': {'Spotify': [
        image(small, 96, role: 'albumCover'),
        image('https://example.test/300.jpg', 300, role: 'albumCover'),
        image(large, 2048, role: 'albumCover'),
      ]}},
    );
    expect(selectArtwork(item, ['Spotify'], {'Spotify'}, 256,
        ArtworkContext.thumbnail).first['url'], 'https://example.test/300.jpg');
  });

  test('cached Google rows acquire bounded variants without metadata fetch', () {
    const original = 'https://lh3.googleusercontent.com/example=w60-h60-l90-rj';
    const upgraded = 'https://lh3.googleusercontent.com/example=s512';
    final item = MusicItem(kind: MusicKind.track, name: 'Song',
      links: {'YM': 'https://music.youtube.com/watch?v=abcdefghijk'},
      source: {'artwork': {'YM': [image(original, 60, role: 'trackArtwork')]}});
    List<Json> rows({(int, int)? Function(String)? measured}) =>
        selectArtwork(item, ['YM'], {'YM'}, 256, ArtworkContext.thumbnail,
            measuredDimensions: measured);
    expect(rows().first['url'], upgraded);
    expect(rows().first['width'], isNull);
    expect(rows().first['derived_from'], original);
    expect(rows(measured: (url) => url == upgraded ? (512, 512) : null)
        .first['width'], 512);
    // A CDN URL promising better quality can actually be tiny. The measured
    // dimensions, not the requested suffix or inherited metadata, win.
    expect(rows(measured: (url) => url == upgraded ? (32, 32) : null)
        .first['url'], original);
    expect(selectArtwork(item, ['YM'], {}, 256, ArtworkContext.thumbnail),
        isEmpty);
  });

  test('SoundCloud rows use a bounded variant, originals stay lazy', () {
    const original = 'https://i1.sndcdn.com/artworks-example-large.jpg';
    const bigger = 'https://i1.sndcdn.com/artworks-example-t500x500.jpg';
    final item = MusicItem(kind: MusicKind.album, name: 'Release',
      links: {'SC': cloud}, source: {'artwork': {'SC':
        soundCloudArtworkVariants([image(original, 100, role: 'albumCover')]),
      }});
    final rows = selectArtwork(item, ['SC'], {'SC'}, 256,
        ArtworkContext.thumbnail);
    expect(rows.first['url'], bigger);
    expect(rows.first['width'], isNull);
    expect(rows.any((r) => (r['url'] as String).endsWith('-original.jpg')),
        isFalse);
    expect(rows.last['url'], original);
  });

  test('YouTube row upgrades mqdefault but leaves speculative maxres lazy', () {
    const low = 'https://i.ytimg.com/vi/abcdefghijk/mqdefault.jpg';
    final item = MusicItem(kind: MusicKind.track, name: 'Video',
      links: {'Y': 'https://www.youtube.com/watch?v=abcdefghijk'},
      source: {'artwork': {'Y': [
        {...image(low, 120, role: 'videoThumbnail'), 'width': 160},
        ...youtubeVideoArtwork('abcdefghijk'),
      ]}});
    final rows = selectArtwork(item, ['Y'], {'Y'}, 256,
        ArtworkContext.thumbnail);
    expect(rows.first['url'], 'https://img.youtube.com/vi/abcdefghijk/hqdefault.jpg');
    expect(rows.any((r) => (r['url'] as String).contains('maxresdefault')), isFalse);
  });

  test('measured original caps transformed SoundCloud quality hints', () {
    const original = 'https://i1.sndcdn.com/artworks-example-original.jpg';
    const transformed = 'https://i1.sndcdn.com/artworks-example-t500x500.jpg';
    final item = MusicItem(kind: MusicKind.album, name: 'Release',
      links: {'Spotify': spotify, 'SC': cloud}, source: {'artwork': {
        'Spotify': [image(large, 300, role: 'albumCover')],
        'SC': [image(transformed, 500, role: 'albumCover'),
          {'url': original, 'original': true, 'role': 'albumCover',
           'derived_from': transformed}],
      }});
    expect(selectArtwork(item, ['SC', 'Spotify'], {'SC', 'Spotify'}, 256,
        ArtworkContext.thumbnail, measuredDimensions: (url) =>
            url == original ? (375, 197) : null).first['url'], large);
  });

  test(
    'wrong profile, banner, unavailable and placeholders are rejected regardless of resolution',
    () {
      final item = MusicItem(
        kind: MusicKind.artist,
        name: 'Artist',
        links: {'SC': cloud},
        source: {
          'artwork': {
            'SC': [
              image(large, 2048, page: 'https://soundcloud.com/other'),
              image('https://example.test/banner', 2048, role: 'artistBanner'),
              {
                ...image('https://example.test/unavailable', 2048),
                'availability': 'unavailable',
              },
              image(
                'https://a1.sndcdn.com/images/default_avatar_large.png',
                100,
              ),
              image(small, 100, page: cloud),
            ],
          },
        },
      );
      expect(
        selectArtwork(
          item,
          ['SC'],
          {'SC'},
          2048,
          ArtworkContext.gallery,
        ).single['url'],
        small,
      );
    },
  );

  test(
    'sparse duplicate observations preserve dimensions, roles and release associations',
    () {
      final before = image(small, 640, page: spotify);
      final after = {
        ...image(small, 80, page: spotify),
        'provenance': 'detail',
      };
      for (final order in [
        [before, after],
        [after, before],
      ]) {
        final merged = mergeArtwork(order).single;
        expect(merged['width'], 640);
        expect(merged['height'], 640);
        expect(merged['provenance'], 'detail');
      }
      expect(
        mergeArtwork([before, image(small, 300, page: cloud)]),
        hasLength(2),
      );
      final hit = Hit(
        kind: 'artists',
        platform: 'Spotify',
        id: 'one',
        title: 'Artist',
        url: spotify,
        artwork: mergeArtwork([before, after]),
      );
      expect(Hit.fromJson(hit.toJson()).artwork, hit.artwork);
    },
  );

  test(
    'known CDN renditions share a family and speculative dimensions stay unknown',
    () {
      const original = 'https://i1.sndcdn.com/avatars-example-large.jpg';
      final variants = soundCloudArtworkVariants([image(original, 100)]);
      expect(variants, hasLength(2));
      expect(variants.last['derived_from'], original);
      expect(variants.last['width'], isNull);
      expect(variants.map(artworkFamily).toSet(), hasLength(1));
    },
  );

  test('legacy Spotify avatar sizes identify one image across restart', () {
    final urls = [
      for (final rendition in ['e5eb', 'f178', '5174'])
        'https://i.scdn.co/image/ab6761610000${rendition}d080864ab0658c762384cb2b',
    ];
    expect(
      urls.map((url) => artworkFamily({'url': url})).toSet(),
      hasLength(1),
    );
  });
  test('Spotify gallery cards retain distinct provider portraits', () {
    final payload = Json.from(
      jsonDecode(
            File(
              'fixtures/goal4_2_spotify_artist_visuals.json',
            ).readAsStringSync(),
          )
          as Map,
    );
    final parsed = parseSpotifyArtwork(payload);
    final gallery = parsed.where(
      (image) => image['role'] == ArtworkRole.artistPortrait.name,
    );
    expect(gallery.map(artworkFamily).toSet(), hasLength(3));
    expect(
      parsed.where((image) => image['role'] == ArtworkRole.artistProfile.name),
      isNotEmpty,
    );
  });

  test(
    'an umbrella release row does not borrow a larger cover from another edition',
    () {
      final selection = MusicItem(
        kind: MusicKind.album,
        name: 'Album',
        links: {'Spotify': spotify, 'SC': cloud},
        source: {
          'releases': [
            {
              'links': {'Spotify': spotify},
            },
            {
              'links': {'SC': cloud},
            },
          ],
          'artwork': {
            'Spotify': [image(small, 120, page: spotify, role: 'albumCover')],
            'SC': [image(large, 1024, page: cloud, role: 'albumCover')],
          },
        },
      );
      expect(
        selectArtwork(
          selection,
          ['SC', 'Spotify'],
          {'SC', 'Spotify'},
          320,
          ArtworkContext.detail,
        ).single['url'],
        small,
      );
    },
  );
}
