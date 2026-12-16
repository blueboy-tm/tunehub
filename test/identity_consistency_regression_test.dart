import 'dart:async';

import 'package:test/test.dart';
import 'package:tunehub_core/src/domain/matching.dart' show cleanTrackTitle;
import 'package:tunehub_core/src/infrastructure/providers/providers.dart'
    show parseYtMusicWatchCounterpart;
import 'package:tunehub_core/tunehub_core.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart'
    show TransientFailureException;

import 'identity_catalog_test.dart' show PageMock, selected;

const _credits = ['Nava', 'June Park', 'Mina'];

Hit recording(
  String provider,
  String id, {
  String title = 'Signals',
  List<String> artists = _credits,
  int duration = 211000,
  String isrc = '',
  bool tentative = false,
}) {
  final host = switch (provider) {
    'YM' => 'music.youtube.com',
    'Y' => 'www.youtube.com',
    _ => 'example.test',
  };
  final youtube = provider == 'Y' || provider == 'YM';
  return Hit(
    kind: 'tracks',
    platform: provider,
    id: id,
    title: title,
    rawTitle: title,
    url: 'https://$host/${youtube ? 'watch?v=$id' : '$provider/$id'}',
    artists: artists,
    durationMs: duration,
    isrc: isrc,
    youtubeId: youtube ? id : '',
    tentative: tentative,
  );
}

PageMock provider(Hit hit, {List<Hit>? cards}) => PageMock(hit.platform, {
  hit.url: SourceDetail(hit),
}, candidates: cards ?? [hit]);

MusicItem _selectedWithCredits(Hit hit) => MusicItem(
  kind: MusicKind.track,
  name: hit.title,
  artists: _credits,
  links: {hit.platform: hit.url},
);

class ControlledPageMock extends PageMock {
  ControlledPageMock(Hit hit)
    : super(hit.platform, {hit.url: SourceDetail(hit)}, candidates: [hit]);

  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<SourceDetail> fetchDetail(
    MusicItem item,
    String url,
    DetailOptions options,
  ) async {
    started.complete();
    await release.future;
    return super.fetchDetail(item, url, options);
  }
}

class UnavailableTrackProvider extends PageMock {
  final String unavailableUrl;
  final Object failure;

  UnavailableTrackProvider(
    List<Hit> cards,
    Hit available,
    Hit unavailable,
    this.failure,
  ) : unavailableUrl = unavailable.url,
      super(available.platform, {
        available.url: SourceDetail(available),
      }, candidates: cards);

  @override
  Future<SourceDetail> fetchDetail(
    MusicItem item,
    String url,
    DetailOptions options,
  ) async {
    if (url == unavailableUrl) {
      fetched.add(url);
      throw failure;
    }
    return super.fetchDetail(item, url, options);
  }
}

void main() {
  test('an unread eligible edition blocks a metadata-only winner', () async {
    final seed = recording('Spotify', 'studio');
    for (final platform in ['Y', 'YM']) {
      final older = recording(platform, 'abcdefghijk');
      final newer = recording(platform, 'lmnopqrstuv', duration: 213000);
      for (final reverseCards in [false, true]) {
        for (final reverseProviders in [false, true]) {
          final cards = reverseCards ? [newer, older] : [older, newer];
          final editions = UnavailableTrackProvider(
            cards,
            newer,
            older,
            platform == 'Y'
                ? TransientFailureException('unavailable')
                : TimeoutException('unavailable'),
          );
          final spotify = provider(seed);
          final y = PageMock('Y', {});
          final adapters = [spotify, editions, if (platform == 'YM') y];
          final result = await IdentityResolver(
            reverseProviders ? adapters.reversed.toList() : adapters,
          ).resolve(selected(seed));
          expect(result.links, {'Spotify': seed.url});
          expect(result.pages.map((page) => page.root), [seed]);
          expect(result.contradictedUrls, isEmpty);
          expect(result.possibleSources.single.track, same(newer));
          expect(
            result.possibleSources.single.toJson()['reason'],
            'incomplete_candidate_verification',
          );
          expect(
            result.providers[platform]!['edition_resolution']['status'],
            'incomplete_candidate_verification',
          );
          expect(result.providers[platform]!['incomplete_candidates'], [
            {'id': older.id, 'url': older.url, 'reason': 'page_unavailable'},
          ]);
          expect(
            result.unresolved[platform]!,
            unorderedEquals([
              {'url': older.url, 'reason': 'page_unavailable'},
              {
                'url': newer.url,
                'reason': 'incomplete_candidate_verification',
                'name': newer.title,
              },
            ]),
          );
          expect(editions.queries, [MusicKind.track]);
          expect(editions.fetched, cards.map((card) => card.url));
          expect(spotify.fetched, [seed.url]);
          expect(y.fetched, isEmpty);
          if (platform == 'YM') {
            expect(result.providers['Y']!['exact_youtube_lookup'], {
              'status': 'not_scheduled',
              'reason': 'incomplete_ym_verification',
            });
          }
        }
      }
    }
  });

  test(
    'a fetched incompatible edition still leaves a unique metadata match',
    () async {
      final seed = recording('Spotify', 'studio');
      final olderCard = recording('Y', 'abcdefghijk');
      final newer = recording('Y', 'lmnopqrstuv');
      final older = olderCard.copyWith(durationMs: 213501);
      final y = PageMock(
        'Y',
        {older.url: SourceDetail(older), newer.url: SourceDetail(newer)},
        candidates: [olderCard, newer],
      );
      final result = await IdentityResolver([
        y,
        provider(seed),
      ]).resolve(selected(seed));
      expect(result.links, {'Spotify': seed.url, 'Y': newer.url});
      expect(result.possibleSources, isEmpty);
      expect(result.providers['Y']!['incomplete_candidates'], isNull);
      expect(
        result.unresolved['Y']!.single['reason'],
        'insufficient_page_evidence',
      );
      expect(y.fetched, [older.url, newer.url]);
    },
  );

  test(
    'exact video ID and matching ISRC still settle incomplete comparisons',
    () async {
      const isrc = 'AAA001234567';
      final older = recording('YM', 'abcdefghijk');
      final newer = recording('YM', 'lmnopqrstuv', isrc: isrc);
      final youtube = recording('Y', newer.id);
      final spotify = recording('Spotify', 'studio', isrc: isrc);
      for (final (seed, proof) in [
        (youtube, 'shared_youtube_resource'),
        (spotify, 'recording_isrc'),
      ]) {
        final ym = UnavailableTrackProvider(
          [older, newer],
          newer,
          older,
          TimeoutException('unavailable'),
        );
        final y = provider(youtube);
        final result = await IdentityResolver([
          if (seed.platform == 'Spotify') provider(seed),
          ym,
          y,
        ]).resolve(selected(seed));
        expect(result.links, {
          seed.platform: seed.url,
          'YM': newer.url,
          'Y': youtube.url,
        });
        expect(
          result.pages
              .singleWhere((page) => page.root.platform == 'YM')
              .evidence,
          proof,
        );
        expect(result.possibleSources, isEmpty);
        expect(result.unresolved['YM']!.single['reason'], 'page_unavailable');
        expect(ym.fetched, [older.url, newer.url]);
        expect(y.fetched, [youtube.url]);
      }
    },
  );

  test(
    'convergence cannot promote metadata after an eligible read failed',
    () async {
      final youtube = recording('Y', 'abcdefghijk', artists: ['Publisher']);
      final music = recording('YM', youtube.id);
      final older = recording('Spotify', 'older');
      final newer = recording('Spotify', 'newer');
      final spotify = UnavailableTrackProvider(
        [newer, older],
        newer,
        older,
        TimeoutException('unavailable'),
      );
      final result = await IdentityResolver([
        spotify,
        provider(music),
        provider(youtube),
      ]).resolve(_selectedWithCredits(youtube));
      expect(result.links, {'Y': youtube.url, 'YM': music.url});
      expect(result.possibleSources.single.track, same(newer));
      expect(
        result.possibleSources.single.reason,
        'incomplete_candidate_verification',
      );
      expect(spotify.fetched, [newer.url, older.url]);
    },
  );

  test(
    'an exact sibling already read can settle an incomplete Y comparison',
    () async {
      final seed = recording('Spotify', 'studio');
      final older = recording('Y', 'abcdefghijk');
      final newer = recording('Y', 'lmnopqrstuv');
      for (final musicId in [newer.id, '12345678901']) {
        final music = recording('YM', musicId);
        final youtube = UnavailableTrackProvider(
          [older, newer],
          newer,
          older,
          TimeoutException('unavailable'),
        );
        final result = await IdentityResolver([
          provider(seed),
          youtube,
          provider(music),
        ]).resolve(selected(seed));
        expect(result.links, {
          'Spotify': seed.url,
          'YM': music.url,
          if (musicId == newer.id) 'Y': newer.url,
        });
        if (musicId == newer.id) {
          expect(
            result.pages
                .singleWhere((page) => page.root.platform == 'Y')
                .evidence,
            'shared_youtube_resource',
          );
          expect(result.possibleSources, isEmpty);
        } else {
          expect(result.possibleSources.single.track, same(newer));
        }
        expect(
          result.providers['Y']!['exact_youtube_lookup']['reason'],
          'incomplete_y_verification',
        );
        expect(youtube.fetched, [older.url, newer.url]);
      }
    },
  );

  test(
    'a failed selected read also counts when its card is eligible',
    () async {
      final seed = recording('Spotify', 'studio');
      final older = recording('Y', 'abcdefghijk');
      final newer = recording('Y', 'lmnopqrstuv');
      final youtube = UnavailableTrackProvider(
        [older, newer],
        newer,
        older,
        TimeoutException('unavailable'),
      );
      final result = await IdentityResolver([provider(seed), youtube]).resolve(
        MusicItem(
          kind: MusicKind.track,
          name: seed.title,
          artists: seed.artists,
          links: {'Spotify': seed.url, 'Y': older.url},
        ),
        revalidate: true,
      );
      expect(result.links, {'Spotify': seed.url});
      expect(result.contradictedUrls, isEmpty);
      expect(result.possibleSources.single.track, same(newer));
      expect(youtube.fetched, [older.url, newer.url]);
    },
  );

  test(
    'incomplete verification leaves existing cross-provider ISRC conflicts intact',
    () async {
      final seed = recording('Spotify', 'studio');
      final music = recording('YM', 'abcdefghijk', isrc: 'AAA001234567');
      final older = recording('SC', 'older');
      final newer = recording('SC', 'newer', isrc: 'AAA001234568');
      final sc = UnavailableTrackProvider(
        [older, newer],
        newer,
        older,
        TimeoutException('unavailable'),
      );
      final y = PageMock('Y', {});
      final result = await IdentityResolver([
        y,
        sc,
        provider(seed),
        provider(music),
      ]).resolve(selected(seed));
      expect(result.links, {'Spotify': seed.url});
      expect(
        result.unresolved['YM']!.single['reason'],
        'conflicting_candidate_isrcs',
      );
      expect(result.possibleSources, isEmpty);
      expect(y.fetched, isEmpty);
    },
  );

  test('watch counterpart is an observation about a distinct native video', () {
    const audio = 'abcdefghijk';
    const video = 'lmnopqrstuv';
    final track = {
      'videoId': audio,
      'videoType': 'MUSIC_VIDEO_TYPE_ATV',
      'counterpart': {
        'videoId': video,
        'videoType': 'MUSIC_VIDEO_TYPE_OMV',
        'thumbnail': 'unneeded',
      },
    };
    expect(parseYtMusicWatchCounterpart(audio, track), {
      'provider': 'YM',
      'source_id': audio,
      'id': video,
      'relationship': 'audio_video_counterpart',
      'provenance': 'exact_watch_track',
      'video_type': 'MUSIC_VIDEO_TYPE_OMV',
    });
    expect(parseYtMusicWatchCounterpart(video, track), isNull);
    expect(
      parseYtMusicWatchCounterpart(audio, {
        'videoId': audio,
        'counterpart': {'videoId': video},
      })?['id'],
      video,
    );
    for (final malformed in [
      null,
      ['wrong shape'],
      {'videoId': 'invalid'},
      {'videoId': audio},
      {'videoId': video, 'videoType': 'MUSIC_VIDEO_TYPE_ATV'},
    ]) {
      expect(
        parseYtMusicWatchCounterpart(audio, {
          ...track,
          'counterpart': malformed,
        }),
        isNull,
      );
    }
  });

  test(
    'asymmetric release evidence and an explicit counterpart stay unverified',
    () async {
      final spotify = recording('Spotify', 'studio');
      final audio = recording('YM', 'abcdefghijk');
      final video = recording('YM', 'lmnopqrstuv', duration: 212000);
      final release = Hit(
        kind: 'albums',
        platform: 'YM',
        id: 'MPREb_fixture',
        title: audio.title,
        url: 'https://music.youtube.com/browse/MPREb_fixture',
        rawReleaseType: 'Single',
        year: '2025',
        releaseTracks: [video],
      );
      final declaration = parseYtMusicWatchCounterpart(audio.id, {
        'videoId': audio.id,
        'videoType': 'MUSIC_VIDEO_TYPE_ATV',
        'counterpart': {
          'videoId': video.id,
          'videoType': 'MUSIC_VIDEO_TYPE_OMV',
        },
      });
      final card = Hit.fromJson({
        ...video.toJson(),
        'video_type': 'MUSIC_VIDEO_TYPE_OMV',
      });
      final ym = PageMock(
        'YM',
        {
          audio.url: SourceDetail(
            audio,
            children: [release],
            metadata: {'watch_counterpart': declaration},
          ),
          video.url: SourceDetail(video),
        },
        candidates: [card, audio],
      );
      final y = PageMock('Y', {});
      final result = await IdentityResolver([
        ym,
        y,
        provider(spotify),
      ]).resolve(selected(spotify));
      expect(result.links, {'Spotify': spotify.url});
      expect(result.pages.map((page) => page.root), [spotify]);
      expect(result.item.source.containsKey('possible_sources'), false);
      expect(result.possibleSources.map((candidate) => candidate.track.id), [
        audio.id,
        video.id,
      ]);
      final sources = result.toJson()['possible_sources'] as List;
      expect(sources.first['watch_counterpart'], declaration);
      expect(sources.first['release_pointers'].single['id'], release.id);
      expect(sources.first['observed_release_tracklists'], [
        {
          'release_id': release.id,
          'track_ids': [video.id],
        },
      ]);
      expect(sources.last['release_pointers'], isEmpty);
      expect(sources.last['search_video_type'], 'MUSIC_VIDEO_TYPE_OMV');
      expect(
        sources.map((source) => source['provenance']),
        everyElement('direct_page'),
      );
      expect(
        sources.map((source) => source['reason']),
        everyElement('multiple_proven_candidates'),
      );
      expect(
        result.providers['YM']!['edition_resolution']['status'],
        'insufficient_edition_evidence',
      );
      expect(result.providers['Y']!['exact_youtube_lookup'], {
        'status': 'not_scheduled',
        'reason': 'ambiguous_ym',
      });
      expect(ym.fetched, [video.url, audio.url]);
      expect(y.fetched, isEmpty);
    },
  );

  test('competing release editions remain separate possible sources', () async {
    final music = recording('YM', 'abcdefghijk');
    final youtube = recording('Y', music.id);
    final original = recording('Spotify', 'edition-a');
    final reissue = recording('Spotify', 'edition-b');
    Hit release(Hit track, String year) => Hit(
      kind: 'albums',
      platform: track.platform,
      id: 'single-${track.id}',
      title: track.title,
      url: 'https://example.test/single-${track.id}',
      rawReleaseType: 'Single',
      year: year,
    );
    final spotify = PageMock(
      'Spotify',
      {
        original.url: SourceDetail(
          original,
          children: [release(original, '2016')],
        ),
        reissue.url: SourceDetail(
          reissue,
          children: [release(reissue, '2025')],
        ),
      },
      candidates: [reissue, original],
    );
    final result = await IdentityResolver([
      spotify,
      provider(youtube),
      provider(music),
    ]).resolve(selected(music));
    expect(result.links, {'YM': music.url, 'Y': youtube.url});
    expect(result.possibleSources.map((source) => source.track.id), [
      original.id,
      reissue.id,
    ]);
    expect(
      result.possibleSources.map(
        (source) => source.toJson()['release_pointers'].single['year'],
      ),
      ['2016', '2025'],
    );
    expect(
      result.possibleSources.map(
        (source) => source.toJson()['observed_release_tracklists'],
      ),
      everyElement(isEmpty),
    );
  });

  test(
    'ambiguity excludes recordings that fail ISRC or duration checks',
    () async {
      final seed = recording('Spotify', 'studio', isrc: 'AAA001234567');
      final first = recording('YM', 'abcdefghijk');
      final second = recording('YM', 'lmnopqrstuv', duration: 213500);
      for (final rejected in [
        recording('YM', '12345678901', isrc: 'AAA001234568'),
        recording('YM', '12345678901', duration: 213501),
      ]) {
        final offered = [rejected, second, first];
        final ym = PageMock('YM', {
          for (final track in offered) track.url: SourceDetail(track),
        }, candidates: offered);
        final result = await IdentityResolver([
          ym,
          provider(seed),
        ]).resolve(selected(seed));
        expect(result.links, {'Spotify': seed.url});
        expect(result.possibleSources.map((source) => source.track.id), [
          first.id,
          second.id,
        ]);
        expect(ym.fetched, offered.map((track) => track.url));
      }
    },
  );

  test(
    'exact Y lookup reuses an attempted URL and honors the provider gate',
    () async {
      final spotify = recording('Spotify', 'studio');
      final music = recording('YM', 'abcdefghijk');
      final card = recording('Y', music.id);
      final direct = card.copyWith(artists: ['Publisher']);
      final youtube = provider(direct, cards: [card]);
      final resolver = IdentityResolver([
        youtube,
        provider(spotify),
        provider(music),
      ]);
      final result = await resolver.resolve(selected(spotify));
      expect(result.links, {
        'YM': music.url,
        'Y': direct.url,
        'Spotify': spotify.url,
      });
      expect(result.providers['Y']!['exact_youtube_lookup'], {
        'status': 'not_scheduled',
        'reason': 'url_already_attempted',
        'url': direct.url,
      });
      expect(youtube.fetched, [direct.url]);
      final skipped = await resolver.resolve(
        selected(spotify),
        skipIdentitySearchFor: {'Y'},
      );
      expect(skipped.links, {'YM': music.url, 'Spotify': spotify.url});
      expect(
        skipped.providers['Y']!['exact_youtube_lookup']['reason'],
        'provider_skipped',
      );
      expect(youtube.fetched, [direct.url]);
      expect(youtube.queries, [MusicKind.track]);
    },
  );

  test(
    'search outcomes distinguish empty results, filtering and failed validation',
    () async {
      final music = recording('YM', 'abcdefghijk');
      final spotify = recording('Spotify', 'studio');
      final sc = recording('SC', 'different', title: 'Other title');
      final y = PageMock('Y', {});
      final wrong = spotify.copyWith(id: 'wrong-id');
      final sp = PageMock(
        'Spotify',
        {spotify.url: SourceDetail(wrong)},
        candidates: [spotify],
      );
      final result = await IdentityResolver([
        provider(music),
        y,
        sp,
        provider(sc),
      ]).resolve(selected(music));
      expect(
        result.providers['Y']!['exact_youtube_lookup']['status'],
        'failed',
      );
      String outcome(String provider) =>
          result.providers[provider]!['identity_queries'].single['outcome']
              as String;
      expect(outcome('Y'), 'no_results');
      expect(outcome('SC'), 'no_eligible_candidates');
      expect(outcome('Spotify'), 'eligible_candidates');
      expect(
        result.unresolved['Spotify']!.single['reason'],
        'page_identity_metadata_mismatch',
      );
      expect(result.possibleSources, isEmpty);
    },
  );

  test(
    'title cleanup handles visualizer markers and an already credited collaboration',
    () {
      expect(
        [
          cleanTrackTitle('Signals | Official Visualizer', _credits),
          cleanTrackTitle(
            'Nava x June Park x Mina - Signals | Official Music Video',
            _credits,
          ),
        ],
        ['Signals', 'Signals'],
      );
    },
  );

  test(
    'exact cross-surface video ID survives publisher-only YouTube metadata',
    () async {
      final music = recording('YM', 'abcdefghijk');
      final youtube = recording('Y', music.id, artists: ['Publisher Releases']);
      final y = provider(youtube);
      final result = await IdentityResolver([
        provider(music),
        y,
      ]).resolve(selected(music));
      expect(y.fetched, [youtube.url]);
      expect(
        result.links,
        {'YM': music.url, 'Y': youtube.url},
        reason:
            'The YM page supplies the exact video ID and recording credits.',
      );
      expect(
        result.pages.singleWhere((page) => page.root.platform == 'Y').evidence,
        'shared_youtube_resource',
      );
      final page = result.pages.singleWhere(
        (page) => page.root.platform == 'Y',
      );
      expect(page.root, same(youtube));
      expect(page.toJson()['page_fetched'], true);
      expect(y.queries, isEmpty);
    },
  );

  test(
    'title cleanup preserves versions, translations and unsupported credits',
    () {
      expect(
        cleanTrackTitle(
          'Nava × Mina - Signals سیگنال (Live) [Official Visualizer]',
          _credits,
        ),
        'Signals سیگنال (Live)',
      );
      expect(
        cleanTrackTitle(
          'Nava x Unknown - Signals | Official Music Video',
          _credits,
        ),
        'Nava x Unknown - Signals',
      );
      expect(
        cleanTrackTitle('Signals | Official Music Video (Remix)', _credits),
        'Signals | Official Music Video (Remix)',
      );
    },
  );

  test(
    'direct exact track lookup requires matching native resource and ISRC',
    () async {
      final music = recording('YM', 'abcdefghijk', isrc: 'AAA001234567');
      final youtube = recording('Y', music.id);
      final other = recording('Y', 'lmnopqrstuv');
      final wrongKind = Hit(
        kind: 'albums',
        platform: 'Y',
        id: music.id,
        youtubeId: music.id,
        title: music.title,
        url: youtube.url,
        artists: music.artists,
      );
      final responses = {
        other.copyWith(url: youtube.url, youtubeId: music.id):
            'page_identity_metadata_mismatch',
        youtube.copyWith(youtubeId: other.id):
            'page_identity_metadata_mismatch',
        youtube.copyWith(url: other.url): 'page_identity_metadata_mismatch',
        youtube.copyWith(platform: 'YM'): 'page_identity_metadata_mismatch',
        wrongKind: 'page_identity_metadata_mismatch',
        youtube.copyWith(isrc: 'AAA001234568'): 'conflicting_isrc',
      };
      for (final entry in responses.entries) {
        final y = PageMock('Y', {youtube.url: SourceDetail(entry.key)});
        final result = await IdentityResolver([
          provider(music),
          y,
        ]).resolve(selected(music));
        expect(y.fetched, [youtube.url]);
        expect(result.links, {'YM': music.url});
        expect(result.unresolved['Y']!.single['reason'], entry.value);
      }
    },
  );

  test(
    'publisher search card with a credited prefix is eligible without proof',
    () async {
      final music = recording('YM', 'abcdefghijk');
      final upload = recording(
        'Y',
        'lmnopqrstuv',
        title: 'Nava x June Park x Mina - Signals | Official Visualizer',
        artists: [],
      );
      final y = provider(upload);
      final result = await IdentityResolver([
        provider(music),
        y,
      ]).resolve(selected(music));
      expect(y.fetched, [
        'https://www.youtube.com/watch?v=${music.id}',
        upload.url,
      ]);
      expect(result.links, {'YM': music.url});
      expect(
        result.unresolved['Y']!.last['reason'],
        'insufficient_page_evidence',
      );
    },
  );

  test(
    'newly verified same-ID music credits enable a bounded proof pass',
    () async {
      final youtube = recording(
        'Y',
        'abcdefghijk',
        artists: ['Publisher Releases'],
      );
      final music = recording('YM', youtube.id);
      final spotify = recording('Spotify', 'signal-studio');
      final selectedAudio = MusicItem(
        kind: MusicKind.track,
        name: music.title,
        artists: music.artists,
        links: {'Y': youtube.url},
      );
      final results = <ResolvedIdentity>[];
      for (final musicProviderFirst in [true, false]) {
        for (final musicResponseFirst in [true, false]) {
          final y = provider(youtube);
          final ym = ControlledPageMock(music);
          final sp = ControlledPageMock(spotify);
          final pending = IdentityResolver([
            if (musicProviderFirst) ...[ym, y, sp] else ...[sp, y, ym],
          ]).resolve(selectedAudio);
          await Future.wait([ym.started.future, sp.started.future]);
          final responseOrder = musicResponseFirst ? [ym, sp] : [sp, ym];
          for (final provider in responseOrder) {
            provider.release.complete();
            await Future<void>.delayed(Duration.zero);
          }
          final result = await pending;
          results.add(result);
          expect(result.unresolved, isEmpty);
          expect(result.pages.map((page) => page.evidence), [
            'shared_youtube_resource',
            'selected_page',
            'recording_metadata',
          ]);
          expect(y.fetched, [youtube.url]);
          expect(y.queries, isEmpty);
          expect(ym.fetched, [music.url]);
          expect(ym.queries, [MusicKind.track]);
          expect(sp.fetched, [spotify.url]);
          expect(sp.queries, [MusicKind.track]);
        }
      }
      expect(
        results.map((result) => result.links),
        everyElement({
          'Y': youtube.url,
          'YM': music.url,
          'Spotify': spotify.url,
        }),
        reason:
            'Reuse direct samples after YM resolves in either response order.',
      );
    },
  );

  test(
    'ambiguous reissues remain unresolved until candidate-specific evidence exists',
    () async {
      final original = recording('Spotify', 'signal-studio');
      final older = recording('YM', 'abcdefghijk');
      final newer = recording('YM', 'lmnopqrstuv', duration: 211500);
      final ym = PageMock(
        'YM',
        {older.url: SourceDetail(older), newer.url: SourceDetail(newer)},
        candidates: [newer, older],
      );
      final result = await IdentityResolver([
        ym,
        provider(original),
      ]).resolve(selected(original));
      expect(ym.fetched, [newer.url, older.url]);
      expect(result.links, {'Spotify': original.url});
      expect(
        result.unresolved['YM']!.map((r) => r['reason']),
        everyElement('multiple_proven_candidates'),
      );
      expect(result.unresolved['YM'], hasLength(2));
      expect(
        result.possibleSources.map((source) => source.reason),
        everyElement('multiple_proven_candidates'),
      );
      expect(
        result.providers['YM']!['edition_resolution']['status'],
        'insufficient_edition_evidence',
      );
      expect(result.providers['YM']!['incomplete_candidates'], isNull);
    },
  );

  test(
    'a fetched publisher upload gains exact proof from a resolved music page',
    () async {
      final spotify = recording('Spotify', 'a');
      final music = recording('YM', 'abcdefghijk');
      final card = recording('Y', music.id);
      final publisher = card.copyWith(artists: ['Publisher']);
      final youtube = provider(publisher, cards: [card]);
      final result = await IdentityResolver([
        provider(spotify),
        youtube,
        provider(music),
      ]).resolve(selected(spotify));
      expect(result.links, {
        'Spotify': spotify.url,
        'YM': music.url,
        'Y': publisher.url,
      });
      final page = result.pages.singleWhere(
        (page) => page.root.platform == 'Y',
      );
      expect(page.evidence, 'shared_youtube_resource');
      expect(page.root, same(publisher));
      expect(result.unresolved, isEmpty);
      expect(youtube.queries, [MusicKind.track]);
      expect(youtube.fetched, [publisher.url]);
    },
  );

  test(
    'a positive fresh page can be compared after the preferred selected page fails',
    () async {
      final preferred = recording('Spotify', 'offline');
      final music = recording('YM', 'abcdefghijk');
      final other = recording('SC', 'signal-studio');
      final youtube = PageMock('Y', {});
      final resolver = IdentityResolver([
        provider(music),
        provider(other),
        PageMock('Spotify', {}),
        youtube,
      ]);
      final result = await resolver.resolve(
        MusicItem(
          kind: MusicKind.track,
          name: music.title,
          artists: music.artists,
          links: {'Spotify': preferred.url, 'YM': music.url, 'SC': other.url},
          source: {'selection_origin': 'search'},
        ),
      );
      expect(result.unresolved['Spotify']!.first['reason'], 'page_unavailable');
      expect(
        result.links,
        {'YM': music.url, 'SC': other.url},
        reason:
            'Two surviving direct pages independently corroborate the recording.',
      );
      expect(result.unresolved.keys, ['Spotify']);
      expect(youtube.fetched, isEmpty);
      expect(youtube.queries, isEmpty);
    },
  );

  test(
    'preferred page failure needs independent compatible survivors',
    () async {
      final preferred = recording('Spotify', 'offline');
      final music = recording('YM', 'abcdefghijk');
      final long = recording('SC', 'different', duration: 213501);
      final sameVideo = recording('Y', music.id);
      for (final (other, searchGroup) in [
        (long, true),
        (sameVideo, true),
        (long, false),
      ]) {
        final ym = provider(music);
        final partner = provider(other);
        final sp = PageMock('Spotify', {});
        final result = await IdentityResolver([partner, sp, ym]).resolve(
          MusicItem(
            kind: MusicKind.track,
            name: music.title,
            artists: _credits,
            links: {
              'Spotify': preferred.url,
              'YM': music.url,
              other.platform: other.url,
            },
            source: {if (searchGroup) 'selection_origin': 'search'},
          ),
          resolveMissing: searchGroup,
        );
        expect(result.links, isEmpty);
        expect(ym.fetched, [music.url]);
        expect(partner.fetched, [other.url]);
        expect(sp.fetched, [preferred.url]);
        expect(ym.queries + partner.queries + sp.queries, isEmpty);
      }
    },
  );

  test(
    'convergence withholds conflicting ISRCs and ambiguous alternatives',
    () async {
      const code = 'AAA001234567';
      final youtube = recording('Y', 'abcdefghijk', artists: ['Publisher']);
      final music = recording('YM', youtube.id, isrc: code);
      final original = recording('Spotify', 'a');
      final alternate = recording('Spotify', 'b', duration: 212000);
      final conflict = original.copyWith(isrc: 'AAA001234568');
      for (final (options, reason) in [
        ([conflict], 'conflicting_isrc'),
        ([original, alternate], 'multiple_proven_candidates'),
      ]) {
        final spotify = PageMock('Spotify', {
          for (final option in options) option.url: SourceDetail(option),
        }, candidates: options);
        final result = await IdentityResolver([
          spotify,
          provider(music),
          provider(youtube),
        ]).resolve(_selectedWithCredits(youtube));
        expect(result.links, {'Y': youtube.url, 'YM': music.url});
        expect(
          result.unresolved['Spotify']!.map((entry) => entry['reason']),
          everyElement(reason),
        );
        expect(spotify.fetched, options.map((option) => option.url));
        expect(spotify.queries, [MusicKind.track]);
      }
    },
  );

  test(
    'an ambiguous exact counterpart cannot support another catalog',
    () async {
      const code = 'AAA001234567';
      final youtube = recording(
        'Y',
        'abcdefghijk',
        artists: ['Publisher'],
        isrc: code,
      );
      final exact = recording('YM', youtube.id);
      final coded = recording('YM', 'lmnopqrstuv', isrc: code);
      final spotify = recording('Spotify', 'a');
      final ym = PageMock(
        'YM',
        {exact.url: SourceDetail(exact), coded.url: SourceDetail(coded)},
        candidates: [exact, coded],
      );
      final result = await IdentityResolver([
        ym,
        provider(spotify),
        provider(youtube),
      ]).resolve(_selectedWithCredits(youtube));
      expect(result.links, {'Y': youtube.url});
      expect(
        result.unresolved['YM']!.map((entry) => entry['reason']),
        everyElement('multiple_proven_candidates'),
      );
      expect(
        result.unresolved['Spotify']!.single['reason'],
        'insufficient_page_evidence',
      );
    },
  );

  test('a metadata match cannot bridge a second duration mismatch', () async {
    final youtube = recording('Y', 'abcdefghijk', artists: ['Publisher']);
    final music = recording('YM', youtube.id);
    final spotify = recording('Spotify', 'a', duration: 213000);
    final soundcloud = recording('SC', 'b', duration: 215000);
    final result = await IdentityResolver([
      provider(soundcloud),
      provider(spotify),
      provider(music),
      provider(youtube),
    ]).resolve(_selectedWithCredits(youtube));
    expect(result.links, {
      'Y': youtube.url,
      'YM': music.url,
      'Spotify': spotify.url,
    });
    expect(
      result.unresolved['SC']!.single['reason'],
      'insufficient_page_evidence',
    );
  });

  test('skipped providers receive no track discovery requests', () async {
    final youtube = recording('Y', 'abcdefghijk', artists: ['Publisher']);
    final music = recording('YM', youtube.id);
    final spotify = provider(recording('Spotify', 'a'));
    final result = await IdentityResolver([
      spotify,
      provider(music),
      provider(youtube),
    ]).resolve(
      _selectedWithCredits(youtube),
      skipIdentitySearchFor: {'Spotify'},
    );
    expect(result.links, {'Y': youtube.url, 'YM': music.url});
    expect(spotify.fetched, isEmpty);
    expect(spotify.queries, isEmpty);
  });

  test('direct source options arrive before the remaining verification work', () async {
    final anchor = recording('SC', 'studio');
    final audio = recording('YM', 'abcdefghijk');
    final video = ControlledPageMock(recording('Y', 'lmnopqrstuv'));
    final provisional = Completer<ResolvedIdentity>();
    final pending = IdentityResolver([
      provider(anchor),
      provider(audio),
      video,
    ]).resolve(
      selected(anchor),
      onProgress: (result) {
        if (result.possibleSources.any((source) => source.track.id == audio.id) &&
            !provisional.isCompleted) {
          provisional.complete(result);
        }
      },
    );
    try {
      await video.started.future;
      final progress = await provisional.future.timeout(const Duration(seconds: 2));
      expect(progress.links, {'SC': anchor.url});
      expect(progress.possibleSources.single.reason, 'verification_pending');
      expect(video.release.isCompleted, isFalse);
    } finally {
      video.release.complete();
    }
    final result = await pending;
    expect(result.links['YM'], audio.url);
    expect(result.possibleSources.where((source) => source.track.id == audio.id), isEmpty);
  });

  test('cancellation during discovery prevents a final track result', () async {
    final youtube = recording('Y', 'abcdefghijk', artists: ['Publisher']);
    final y = provider(youtube);
    final music = ControlledPageMock(recording('YM', youtube.id));
    final token = CancellationToken();
    final progress = <ResolvedIdentity>[];
    final pending = IdentityResolver([music, y]).resolve(
      _selectedWithCredits(youtube),
      cancellation: token,
      onProgress: progress.add,
    );
    final cancelled = expectLater(pending, throwsA(isA<SearchCancelled>()));
    await music.started.future;
    token.cancel();
    music.release.complete();
    await cancelled;
    expect(progress.map((entry) => entry.links), [
      {'Y': youtube.url},
    ]);
    expect(progress.single.possibleSources, isEmpty);
    expect(y.fetched, [youtube.url]);
    expect(y.queries, isEmpty);
    expect(music.queries, [MusicKind.track]);
    expect(music.fetched, hasLength(1));
  });

  test(
    'publisher uploads and incompatible recordings cannot prove identity',
    () async {
      final anchor = recording('Spotify', 'original', isrc: 'AAA001234567');
      final alternatives = [
        recording(
          'Y',
          'abcdefghijk',
          title: 'Nava × June Park × Mina - Signals | Official Visualizer',
          artists: ['Publisher Releases'],
          tentative: true,
        ),
        recording('Y', 'lmnopqrstuv', title: 'Signals (Cover)'),
        recording('Y', '12345678901', title: 'Signals (Remix)'),
        recording('Y', '12345678902', title: 'Signals (Live)'),
        recording('Y', '12345678903', duration: 223000),
        recording('Y', '12345678904', isrc: 'AAA001234568'),
        recording('Y', '12345678905', artists: ['Unrelated Artist']),
      ];
      for (final alternate in alternatives) {
        final result = await IdentityResolver([
          provider(anchor),
          provider(alternate),
        ]).resolve(selected(anchor));
        expect(result.links, {
          'Spotify': anchor.url,
        }, reason: alternate.rawTitle);
      }
    },
  );
}
