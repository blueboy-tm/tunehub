import 'dart:async';

import 'package:test/test.dart';
import 'package:tunehub_core/src/domain/matching.dart' show cleanTrackTitle;
import 'package:tunehub_core/tunehub_core.dart';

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

void main() {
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

  test('cancellation during discovery prevents a final track result', () async {
    final youtube = recording('Y', 'abcdefghijk', artists: ['Publisher']);
    final music = ControlledPageMock(recording('YM', youtube.id));
    final token = CancellationToken();
    final progress = <ResolvedIdentity>[];
    final pending = IdentityResolver([music, provider(youtube)]).resolve(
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
