import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/history/application/listening_history_controller.dart';
import 'package:tunehub_app/features/history/domain/listening_event.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/recommendations/application/home_feed.dart';
import 'package:tunehub_app/features/recommendations/application/related_tracks.dart';
import 'package:tunehub_app/features/recommendations/application/for_you.dart';
import 'package:tunehub_app/features/search/presentation/search_home.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'playback_test.dart' show FakePolicy;
import 'widget_test.dart' show model, CountingProvider;

final now = DateTime.now().toUtc();
MusicItem track(String id, String title, String artist, {String? artistId}) =>
    MusicItem(
      kind: MusicKind.track,
      name: title,
      artists: [artist],
      links: {'YM': 'https://music.youtube.com/watch?v=$id'},
      source: {
        if (artistId != null)
          'recommendation_artist_page':
              'https://music.youtube.com/channel/$artistId',
        if (artistId != null) 'recommendation_source': 'youtube_music_radio',
      },
    );
ListeningEvent heard(int n, String id, String title, String artist, int ms) =>
    ListeningEvent(
      id: n.toRadixString(16).padLeft(32, '0'),
      reference: LibraryReference(
        MusicKind.track,
        'YM',
        'https://music.youtube.com/watch?v=$id',
      ),
      title: title,
      artists: [artist],
      startedAt: now.subtract(Duration(days: n)),
      lastPlayedAt: now.subtract(Duration(days: n)),
      listenedMs: ms,
    );
final history = ListeningHistory([
  heard(1, 'aaaaaaaaaaa', 'Rap seed', 'Artist A', 120000),
  heard(2, 'bbbbbbbbbbb', 'Classical seed', 'Artist B', 120000),
  heard(3, 'ccccccccccc', 'Other rap', 'Artist A', 60000),
]);

class FixtureCharts extends PublicMusicCharts {
  int calls = 0;
  @override
  Future<MusicChart?> fetch(String region) async {
    calls++;
    return MusicChart(region, ChartSource.appleMusic, '', [
      const ChartTrack(1, 'chart', 'Regional track', 'Regional artist', null),
    ]);
  }
}

void main() {
  test(
    'distinct weighted listening anchors, duplicates and disabled source',
    () {
      final plan = homeTastePlan(
        history,
        [],
        ProviderSelection(active: ['YM']),
        now,
      );
      expect(plan.seeds.map((i) => i.artists.first), ['Artist A', 'Artist B']);
      expect(
        homeTastePlan(history, [], ProviderSelection(active: []), now).seeds,
        isEmpty,
      );
      expect(
        recentHomeTracks(history, ProviderSelection(active: ['YM'])),
        hasLength(3),
      );
    },
  );
  test('groups overlapping affinity without merging independent tastes', () {
    final a = track('aaaaaaaaaaa', 'Seed A', 'Artist A');
    final b = track('bbbbbbbbbbb', 'Seed B', 'Artist B');
    final c = track('ccccccccccc', 'Seed C', 'Artist C');
    final x = track('ddddddddddd', 'Related X', 'Related X');
    final y = track('eeeeeeeeeee', 'Related Y', 'Related Y');
    final z = track('fffffffffff', 'Classical recommendation', 'Classical Z');
    expect(
      groupHomeShelves([
        HomeTasteShelf(a, [x, y]),
        HomeTasteShelf(b, [z]),
      ]),
      hasLength(2),
    );
    expect(
      groupHomeShelves([
        HomeTasteShelf(a, [x, y]),
        HomeTasteShelf(c, [x, y]),
        HomeTasteShelf(b, [z]),
      ]),
      hasLength(2),
    );
    final artist = track(
      'ggggggggggg',
      'New track',
      'New artist',
      artistId: 'UCaaaaaaaaaaaaaaaaaaaaaa',
    );
    expect(
      homeDiscoveryArtists(
        [
          HomeTasteShelf(a, [artist]),
        ],
        [a],
      ).single.links,
      {'YM': 'https://music.youtube.com/channel/UCaaaaaaaaaaaaaaaaaaaaaa'},
    );
    expect(
      homeDiscoveryArtists(
        [
          HomeTasteShelf(a, [artist]),
        ],
        [artist],
      ),
      isEmpty,
    );
  });
  test('artist profiles preserve correctly anchored native artwork', () {
    const page = 'https://music.youtube.com/channel/UCaaaaaaaaaaaaaaaaaaaaaa';
    final item = MusicItem(
      kind: MusicKind.track,
      name: 'Related',
      artists: ['New artist'],
      links: {'YM': 'https://music.youtube.com/watch?v=ggggggggggg'},
      source: {
        'recommendation_source': 'youtube_music_radio',
        'recommendation_artist_page': page,
        'recommendation_artist_artwork': [
          {
            'url': 'https://yt3.googleusercontent.com/fixture',
            'provider': 'YM',
            'entity_url': page,
            'role': 'artistProfile',
          },
          {
            'url': 'https://i.ytimg.com/vi/fixture/default.jpg',
            'provider': 'YM',
            'entity_url': 'https://music.youtube.com/watch?v=ggggggggggg',
            'role': 'trackArtwork',
          },
        ],
      },
    );
    final artist = homeDiscoveryArtists([
      HomeTasteShelf(item, [item]),
    ], []).single;
    final images = artworkList((artist.source['artwork'] as Map)['YM']);
    expect(images, hasLength(1));
    expect(images.single['entity_url'], page);
    expect(images.single['role'], 'artistProfile');
  });

  test(
    'loads public seeds automatically into separate shelves and reuses cached results',
    () async {
      var calls = 0;
      final c = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          listeningHistoryProvider.overrideWith((_) => Stream.value(history)),
          relatedTracksLoaderProvider.overrideWithValue((
            seed,
            _,
            _,
            excluded,
            cancelled,
          ) async {
            calls++;
            expect(seed.links.keys, ['YM']);
            return seed.artists.first == 'Artist A'
                ? [track('ddddddddddd', 'Related rap', 'Rap colleague')]
                : [
                    track(
                      'eeeeeeeeeee',
                      'Related classical',
                      'Classical colleague',
                    ),
                  ];
          }),
        ],
      );
      addTearDown(c.dispose);
      // Ensure the history stream has emitted before opening Home.
      final hs = c.listen(listeningHistoryProvider, (_, _) {});
      await c.read(listeningHistoryProvider.future);
      Future<HomeFeedSnapshot> load() async {
        final done = Completer<HomeFeedSnapshot>();
        final sub = c.listen(homeFeedProvider, (_, next) {
          final value = next.asData?.value;
          if (value != null &&
              !value.loading &&
              value.shelves.length == 2 &&
              !done.isCompleted) {
            done.complete(value);
          }
        }, fireImmediately: true);
        final result = await done.future.timeout(const Duration(seconds: 8));
        sub.close();
        return result;
      }

      expect((await load()).shelves.map((s) => s.seed.artists.first), [
        'Artist A',
        'Artist B',
      ]);
      expect(calls, 2);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect((await load()).shelves, hasLength(2));
      expect(calls, 2);
      hs.close();
    },
  );
  testWidgets(
    'home automatically shows personal and regional shelves without generate button',
    (tester) async {
      final discovery = model([CountingProvider('YM')]);
      addTearDown(discovery.dispose);
      final charts = FixtureCharts();
      var calls = 0;
      final c = ProviderContainer(
        overrides: [
          discoveryProvider.overrideWithValue(discovery),
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          listeningHistoryProvider.overrideWith((_) => Stream.value(history)),
          publicChartsProvider.overrideWithValue(charts),
          relatedTracksLoaderProvider.overrideWithValue((
            seed,
            _,
            _,
            excluded,
            _,
          ) async {
            calls++;
            if (excluded.any((item) => item.name == 'Related rap')) {
              return [
                track('hhhhhhhhhhh', 'More rap', 'Another rap colleague'),
              ];
            }
            return seed.artists.first == 'Artist A'
                ? [track('ddddddddddd', 'Related rap', 'Rap colleague')]
                : [
                    track(
                      'eeeeeeeeeee',
                      'Related classical',
                      'Classical colleague',
                    ),
                  ];
          }),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: SearchHome(
                history: const [],
                onSearch: (_) {},
                onFocusSearch: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(charts.calls, 1);
      expect(find.text('Generate suggestions'), findsNothing);
      expect(find.text('Listen again'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Related rap'), 200);
      expect(find.text('Related rap'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Related classical'), 200);
      expect(find.text('Related classical'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Regional track'), 200);
      expect(find.text('Regional track'), findsOneWidget);
      final viewMore = find.byKey(
        const ValueKey('home-view-more-Because you listen to Artist A'),
      );
      await tester.scrollUntilVisible(viewMore, -200);
      await tester.tap(viewMore);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text('Related rap'), findsOneWidget);
      expect(find.text('More rap'), findsOneWidget);
      expect(calls, 3);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
