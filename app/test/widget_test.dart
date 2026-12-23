import 'dart:async';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/app/router.dart';
import 'package:tunehub_app/app/tunehub_app.dart';
import 'package:tunehub_app/features/discovery/presentation/detail_page.dart';
import 'package:tunehub_app/features/discovery/domain/detail_facts.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/application/music_queue.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/recommendations/application/related_tracks.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'playback_test.dart' show FakeBackend, FakePolicy, media, format;
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/shared/widgets/music_tiles.dart';
import 'package:tunehub_app/shared/widgets/brand_assets.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';
import 'package:tunehub_app/shared/widgets/sort_menu.dart';
import 'package:tunehub_app/shared/domain/catalog_sort.dart';
import 'package:tunehub_app/features/search/presentation/search_result_sections.dart';
import 'package:tunehub_core/tunehub_core.dart';

class CountingProvider implements DetailProvider, IdentitySearchProvider {
  @override
  final String platform;
  final queries = <String>[];
  final pending = <String, Completer<ProviderResult>>{};
  int lookups = 0;
  int identitySearches = 0;
  bool offline = false;

  CountingProvider(this.platform);

  Hit hit(String title) => Hit(
    kind: 'tracks',
    platform: platform,
    id: title,
    title: title,
    url: 'https://example.test/$platform/$title',
    artists: ['Artist'],
  );

  @override
  Future<ProviderResult> search(String query, {int limit = 10}) {
    queries.add(query);
    return pending[query]?.future ?? Future.value(ProviderResult([hit(query)]));
  }

  @override
  Future<ProviderResult> searchIdentity(
    MusicKind kind,
    String query, {
    int limit = 10,
  }) async {
    identitySearches++;
    return const ProviderResult([]);
  }

  @override
  Future<SourceDetail> fetchDetail(
    MusicItem item,
    String url,
    DetailOptions options,
  ) async {
    lookups++;
    if (offline) throw StateError('Offline');
    return SourceDetail(hit(item.name));
  }

  @override
  void close() {}
}

class DelayedDetail extends CountingProvider {
  DelayedDetail(super.platform);
  final response = Completer<SourceDetail>();

  @override
  Future<SourceDetail> fetchDetail(
    MusicItem item,
    String url,
    DetailOptions options,
  ) {
    lookups++;
    return response.future;
  }
}

class OrderedProvider extends CountingProvider {
  final List<String> starts;

  OrderedProvider(super.platform, this.starts);

  @override
  Future<ProviderResult> search(String query, {int limit = 10}) {
    starts.add(platform);
    return super.search(query, limit: limit);
  }
}

class GrowingCatalog extends CountingProvider
    implements IncrementalDetailProvider {
  GrowingCatalog() : super('Spotify');

  static const artist = Hit(
    kind: 'artists',
    platform: 'Spotify',
    id: 'artist',
    title: 'Artist',
    url: 'https://example.test/artist',
  );

  Hit get sampleAlbum => Hit(
    kind: 'albums',
    platform: 'Spotify',
    id: 'release',
    title: 'Release',
    url: 'https://example.test/release',
    artists: const ['Artist'],
    artistIds: const {'Artist': 'artist'},
    releaseTracks: [hit('First')],
    releaseMetadata: const {'type': 'ALBUM'},
  );

  @override
  Future<SourceDetail> fetchDetail(
    MusicItem item,
    String url,
    DetailOptions options,
  ) async {
    lookups++;
    return SourceDetail(artist, children: [hit('First'), sampleAlbum]);
  }

  @override
  Future<SourceDetail> extendDetail(
    MusicItem item,
    String url,
    DetailOptions options,
    SourceDetail previous,
  ) async {
    lookups++;
    return SourceDetail(
      artist,
      children: options.trackLimit > 100 ? [hit('Second')] : previous.children,
    );
  }
}

class LongCatalog extends GrowingCatalog {
  int pages = 0;

  @override
  Future<SourceDetail> fetchDetail(
    MusicItem item,
    String url,
    DetailOptions options,
  ) async {
    lookups++;
    return SourceDetail(
      GrowingCatalog.artist,
      children: [for (var i = 1; i <= 50; i++) hit('Track $i')],
    );
  }

  @override
  Future<SourceDetail> extendDetail(
    MusicItem item,
    String url,
    DetailOptions options,
    SourceDetail previous,
  ) async {
    if (options.trackLimit <= 100) return previous;
    pages++;
    return SourceDetail(
      GrowingCatalog.artist,
      children: [sampleAlbum, hit('Track 1'), hit('New track $pages')],
    );
  }
}

Discovery model(
  List<DetailProvider> providers, {
  LocalRepository? repository,
}) => Discovery(
  repository ?? LocalRepository(MemoryIdentityCacheStore()),
  MemoryIdentityCacheStore(),
  providers,
  debounce: const Duration(milliseconds: 50),
);

// The test owns the session; only inject it into this widget subtree.
Widget _detailHarness(Discovery discovery, DetailEntry entry) => ProviderScope(
  overrides: [
    discoveryProvider.overrideWithValue(discovery),
    navigationProvider.overrideWithValue(const TuneHubRouter()),
  ],
  child: MaterialApp(supportedLocales: AppLocalizations.supportedLocales, localizationsDelegates: AppLocalizations.localizationsDelegates, home: DetailScreen(entry: entry)),
);

/// Target the outer detail viewport, not the filter's internal Scrollable.
Finder _detailScrollable() => find.descendant(
  of: find.byType(CustomScrollView),
  matching: find.byType(Scrollable),
).first;

/// Lazy slivers need to build the target before ensureVisible can reveal it.
/// Start from the top when the target is not mounted (it may be above us).
Future<void> _revealDetail(WidgetTester tester, Finder target) async {
  final scrollable = _detailScrollable();
  if (target.evaluate().isEmpty) {
    final position = tester.state<ScrollableState>(scrollable).position;
    position.jumpTo(position.minScrollExtent);
    await tester.pumpAndSettle();
    // Use measured viewport offsets rather than dragUntilVisible, which
    // unconditionally calls element(target) when its scroll budget expires.
    // A missing target should produce an assertion with its actual finder.
    for (var step = 0; step < 60 && target.evaluate().isEmpty; step++) {
      final next = (position.pixels + position.viewportDimension / 2)
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      if (next <= position.pixels) break;
      position.jumpTo(next);
      await tester.pumpAndSettle();
    }
  }
  expect(target, findsOneWidget,
      reason: 'Detail target must be mounted after revealing: $target');
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
}

/// Tap the actual interactive menu row, not its non-hit-testable Text child.
Future<void> _selectSortOption(WidgetTester tester, MusicSort value) async {
  final item = find.byWidgetPredicate(
    (widget) => widget is CheckedPopupMenuItem<MusicSort> &&
        widget.value == value,
  );
  expect(item, findsOneWidget);
  await tester.ensureVisible(item);
  await tester.pumpAndSettle();
  expect(item.hitTestable(), findsOneWidget);
  await tester.tap(item.hitTestable());
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('artist catalog keyboard dismisses on outside tap, drag, and Search without clearing the filter', (tester) async {
    final provider = CountingProvider('Spotify');
    final discovery = model([provider]);
    addTearDown(discovery.dispose);
    final entry = discovery.entryFor(MusicItem(kind: MusicKind.artist,
      name: 'Artist', links: {'Spotify': 'https://open.spotify.com/artist/fixture'}));
    entry.snapshot = {'tracks': [
      for (var i = 0; i < 30; i++) {'name': 'Song $i', 'links': {'Spotify': 'https://example.test/song$i'}},
    ]};
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.pumpWidget(_detailHarness(discovery, entry));
    await tester.pumpAndSettle();
    final filter = find.byKey(const Key('artist-catalog-filter'));
    await _revealDetail(tester, filter);
    await tester.enterText(filter, 'Song');
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(filter);
    expect(field.focusNode!.hasFocus, isTrue);
    await tester.tap(find.byType(AppBar));
    await tester.pumpAndSettle();
    expect(field.focusNode!.hasFocus, isFalse);
    expect(field.controller!.text, 'Song');
    await _revealDetail(tester, filter);
    await tester.tap(filter);
    await tester.pumpAndSettle();
    expect(field.focusNode!.hasFocus, isTrue);
    final scroll = find.byType(CustomScrollView).first;
    expect(tester.widget<CustomScrollView>(scroll).keyboardDismissBehavior, ScrollViewKeyboardDismissBehavior.onDrag);
    await tester.dragFrom(tester.getBottomLeft(scroll) + const Offset(100, -40), const Offset(0, -220));
    await tester.pumpAndSettle();
    expect(field.focusNode!.hasFocus, isFalse);
    expect(field.controller!.text, 'Song');
    await _revealDetail(tester, filter);
    await tester.tap(filter);
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(field.focusNode!.hasFocus, isFalse);
    expect(field.controller!.text, 'Song');
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });
  testWidgets('artist release grid filters loaded releases and clears locally', (tester) async {
    final provider = CountingProvider('Spotify');
    final discovery = model([provider]);
    addTearDown(discovery.dispose);
    final entry = discovery.entryFor(MusicItem(kind: MusicKind.artist,
        name: 'Artist', links: {'Spotify': 'https://open.spotify.com/artist/fixture'}));
    entry.snapshot = {
      'albums': [
        for (final name in ['Café Nights', 'Other release'])
          {'name': name, 'release_type': 'album',
           'links': {'Spotify': 'https://example.test/release/$name'}},
      ],
    };
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(_detailHarness(discovery, entry));
    await tester.pumpAndSettle();
    final filter = find.byKey(const Key('artist-catalog-filter'));
    if (filter.evaluate().isEmpty) {
      await tester.scrollUntilVisible(filter, 120, scrollable: find.byType(Scrollable).first);
    }
    final l = AppLocalizations.of(tester.element(filter))!;
    final albums = find.widgetWithText(ChoiceChip, l.albums);
    await tester.ensureVisible(albums);
    await tester.tap(albums);
    await tester.pumpAndSettle();
    await tester.ensureVisible(filter);
    await tester.enterText(filter, 'CAFE');
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final grid = find.byType(SliverGrid);
    if (grid.evaluate().isEmpty) {
      await tester.scrollUntilVisible(find.text('Café Nights'), 120,
          scrollable: find.byType(Scrollable).first);
    }
    expect(grid, findsOneWidget);
    expect(find.text('Café Nights'), findsOneWidget);
    expect(find.text('Other release'), findsNothing);
    tester.view.physicalSize = const Size(320, 844);
    await tester.pumpAndSettle();
    final row = find.widgetWithText(ItemTile, 'Café Nights');
    await _revealDetail(tester, row);
    expect(row, findsOneWidget);
    expect(grid, findsNothing);
    expect(find.text('Other release'), findsNothing);
    expect(tester.widget<TextField>(filter).controller?.text, 'CAFE');
    await tester.ensureVisible(filter);
    await tester.tap(find.descendant(of: filter, matching: find.byTooltip(l.clearSearch)));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(filter).controller?.text, isEmpty);
    expect(entry.rows(MusicKind.album), hasLength(2));
    expect(provider.queries, isEmpty);
    expect(provider.lookups, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('home shows only saved recent content and history without search traffic', (tester) async {
    final provider = CountingProvider('Spotify');
    final repository = LocalRepository(MemoryIdentityCacheStore());
    await repository.remember(Collection.recent, {
      'key': 'saved-artist', 'kind': 'artist', 'name': 'Saved artist',
      'links': {'Spotify': 'https://open.spotify.com/artist/saved'},
    }, 'key');
    final discovery = model([provider], repository: repository);
    discovery.updateSettings(languageTag: 'en');
    discovery.history = ['Saved query'];
    await tester.pumpWidget(MusicApp(discovery: discovery));
    await tester.pumpAndSettle();
    expect(find.text('Find your next favorite'), findsOneWidget);
    expect(find.text('Saved query'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Saved artist'), 180,
        scrollable: find.descendant(of: find.byKey(const PageStorageKey('search-home')),
            matching: find.byType(Scrollable)));
    expect(find.text('Saved artist'), findsOneWidget);
    expect(provider.queries, isEmpty);
    expect(provider.lookups, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('iOS search dismisses keyboard on outside touch and drag', (tester) async {
    final provider = CountingProvider('Spotify');
    final discovery = model([provider]);
    discovery.updateSettings(active: {'Spotify'}, languageTag: 'en');
    await tester.pumpWidget(MusicApp(discovery: discovery));
    await tester.pumpAndSettle();

    final field = find.byKey(const Key('search-field'));
    final focus = tester.widget<TextField>(field).focusNode!;
    final home = find.byKey(const PageStorageKey('search-home'));
    expect(tester.widget<ListView>(home).keyboardDismissBehavior,
        ScrollViewKeyboardDismissBehavior.onDrag);
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    await tester.drag(home, const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isFalse);

    await tester.enterText(field, 'Song');
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
    final calls = List.of(provider.queries);
    expect(focus.hasFocus, isTrue);
    final status = find.byKey(const Key('search-source-status'));
    await tester.tap(status);
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isFalse);
    expect(find.byType(ProviderStatus), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, 'Song');

    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    final results = find.byType(CustomScrollView);
    expect(tester.widget<CustomScrollView>(results).keyboardDismissBehavior,
        ScrollViewKeyboardDismissBehavior.onDrag);
    await tester.drag(results, const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isFalse);
    expect(tester.widget<TextField>(field).controller!.text, 'Song');
    expect(provider.queries, calls);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('Enter does not restart search; source status expands locally', (tester) async {
    final provider = CountingProvider('Spotify');
    final discovery = model([provider]);
    discovery.updateSettings(languageTag: 'en');
    await tester.pumpWidget(MusicApp(discovery: discovery));
    final field = find.byKey(const Key('search-field'));
    await tester.enterText(field, 'Song');
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
    final rows = discovery.searchRows;
    final calls = List.of(provider.queries);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(discovery.searchRows, same(rows));
    expect(provider.queries, calls);
    expect(find.byType(ProviderStatus), findsNothing);
    final status = find.byKey(const Key('search-source-status'));
    await tester.tap(status);
    await tester.pumpAndSettle();
    expect(find.byType(ProviderStatus), findsOneWidget);
    expect(provider.queries, calls);
    expect(tester.takeException(), isNull);
  });

  testWidgets('track long press opens common actions without starting playback', (tester) async {
    final provider = CountingProvider('Spotify');
    final discovery = model([provider]);
    discovery.updateSettings(languageTag: 'en');
    await tester.pumpWidget(MusicApp(discovery: discovery));
    await tester.enterText(find.byKey(const Key('search-field')), 'Song');
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
    final tile = find.widgetWithText(ItemTile, 'Song');
    await tester.ensureVisible(tile);
    await tester.longPress(find.descendant(of: tile, matching: find.byType(ListTile)));
    await tester.pumpAndSettle();
    expect(find.text('View track details'), findsOneWidget);
    expect(find.text('Play'), findsNothing);
    expect(provider.queries, ['Song']);
    expect(provider.lookups, 0);
  });

  test('grouped search preserves exact row IDs and relative category order', () {
    MusicItem item(MusicKind kind, String name) => MusicItem(
      kind: kind, name: name, links: {'Spotify': 'https://example.test/$name'},
    );
    final rows = catalogSortRows([
      item(MusicKind.track, 'Track Z'),
      item(MusicKind.artist, 'Artist B'),
      item(MusicKind.album, 'Release A'),
      item(MusicKind.track, 'Track A'),
      item(MusicKind.artist, 'Artist A'),
    ], (item) => item.links.values.single);
    final grouped = groupSearchResults(rows);
    expect(grouped.keys, searchSectionOrder);
    expect(grouped[MusicKind.artist], [rows[1], rows[4]]);
    expect(grouped[MusicKind.album], [rows[2]]);
    expect(grouped[MusicKind.track], [rows[0], rows[3]]);
  });

  testWidgets('search overview previews categories and View more uses loaded results', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final provider = CountingProvider('Spotify');
    final response = Completer<ProviderResult>();
    provider.pending['Mix'] = response;
    final discovery = model([provider]);
    discovery.updateSettings(active: {'Spotify'}, languageTag: 'en');
    await tester.pumpWidget(MusicApp(discovery: discovery));
    await tester.enterText(find.byKey(const Key('search-field')), 'Mix');
    await tester.pump(const Duration(milliseconds: 60));
    response.complete(ProviderResult([
      for (var i = 0; i < 5; i++) ...[
        Hit(kind: 'artists', platform: 'Spotify', id: 'artist$i',
          title: 'Artist $i', url: 'https://example.test/artist/$i'),
        Hit(kind: 'albums', platform: 'Spotify', id: 'release$i',
          title: 'Release $i', url: 'https://example.test/release/$i',
          artists: ['Artist $i']),
        provider.hit('Track $i'),
      ],
    ]));
    await tester.pumpAndSettle();
    final rows = List.of(discovery.searchRows);
    final calls = List.of(provider.queries);
    final artists = find.byKey(const ValueKey(('search-section', MusicKind.artist)));
    final releases = find.byKey(const ValueKey(('search-section', MusicKind.album)));
    final tracks = find.byKey(const ValueKey(('search-section', MusicKind.track)), skipOffstage: false);
    expect(artists, findsOneWidget);
    expect(releases, findsOneWidget);
    expect(tracks, findsOneWidget);
    final artistRows = rows.where((row) => row.kind == MusicKind.artist).toList();
    expect(artistRows.length, greaterThan(3));
    final hiddenArtist = artistRows.last.name;
    final artistRail = find.byKey(const PageStorageKey(('search-rail', MusicKind.artist)));
    final releaseRail = find.byKey(const PageStorageKey(('search-rail', MusicKind.album)));
    final vertical = find.descendant(
      of: find.byKey(const PageStorageKey<(String, String, MusicKind?, ReleaseType?)>(('search-scroll', 'Mix', null, null))),
      matching: find.byWidgetPredicate((widget) =>
          widget is Scrollable && axisDirectionToAxis(widget.axisDirection) == Axis.vertical),
    );
    Finder horizontal(Finder rail) => find.descendant(
      of: rail, matching: find.byType(Scrollable),
    );
    expect(tester.widget<ListView>(artistRail).scrollDirection, Axis.horizontal);
    expect(find.descendant(of: artists, matching: find.text(hiddenArtist)).hitTestable(),
        findsNothing);
    await tester.ensureVisible(artistRail);
    await tester.pumpAndSettle();
    final verticalPosition = tester.state<ScrollableState>(vertical).position;
    final before = verticalPosition.pixels;
    await tester.drag(artistRail, const Offset(-220, 0));
    await tester.pumpAndSettle();
    final artistPosition = tester.state<ScrollableState>(horizontal(artistRail)).position;
    expect(artistPosition.pixels, greaterThan(0));
    expect(verticalPosition.pixels, closeTo(before, .1));
    final releaseRows = rows.where((row) => row.kind == MusicKind.album).toList();
    expect(releaseRows.length, greaterThan(3));
    await tester.scrollUntilVisible(releaseRail, 150, scrollable: vertical);
    await tester.pumpAndSettle();
    expect(tester.widget<ListView>(releaseRail).scrollDirection, Axis.horizontal);
    final releasePosition = tester.state<ScrollableState>(horizontal(releaseRail)).position;
    expect(releasePosition.pixels, 0);
    await tester.drag(releaseRail, const Offset(-220, 0));
    await tester.pumpAndSettle();
    expect(releasePosition.pixels, greaterThan(0));
    expect(provider.queries, calls);
    final more = find.byKey(const ValueKey(('search-view-more', MusicKind.artist)), skipOffstage: false);
    await tester.ensureVisible(more);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(artists, findsNothing);
    expect(find.widgetWithText(ChoiceChip, 'Artists'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Artists')).selected, isTrue);
    final scroll = find.byKey(const PageStorageKey<(String, String, MusicKind?, ReleaseType?)>(('search-scroll', 'Mix', MusicKind.artist, null)));
    await tester.scrollUntilVisible(find.widgetWithText(ItemTile, hiddenArtist), 160,
      scrollable: find.descendant(of: scroll, matching: find.byType(Scrollable)));
    expect(find.widgetWithText(ItemTile, hiddenArtist), findsOneWidget);
    expect(find.widgetWithText(ItemTile, 'Release 0'), findsNothing);
    expect(discovery.searchRows, rows);
    expect(provider.queries, calls);
    expect(provider.lookups, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search sort is local, resets and keeps its choice per category', (tester) async {
    final provider = CountingProvider('Spotify');
    final response = Completer<ProviderResult>();
    provider.pending['Song'] = response;
    final discovery = model([provider]);
    discovery.updateSettings(languageTag: 'en');
    await tester.pumpWidget(MusicApp(discovery: discovery));
    await tester.enterText(find.byKey(const Key('search-field')), 'Song');
    await tester.pump(const Duration(milliseconds: 60));
    response.complete(ProviderResult([
      provider.hit('Song Z').copyWith(durationMs: 120000),
      provider.hit('Song A').copyWith(durationMs: 90000),
    ]));
    await tester.pumpAndSettle();
    final native = discovery.searchRows.map((row) => row.name).toList();
    expect(native, hasLength(2));
    final calls = List.of(provider.queries);
    final lookups = provider.lookups;
    final menu = find.byKey(const Key('search-sort'));
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await _selectSortOption(tester, MusicSort.titleAsc);
    expect(tester.widget<SortMenu>(menu).selected, MusicSort.titleAsc);
    List<String> titles() => tester.widgetList<ItemTile>(find.byType(ItemTile))
        .map((tile) => tile.item.name).toList();
    expect(titles(), ['Song A', 'Song Z']);
    final localization = AppLocalizations.of(tester.element(menu))!;
    await tester.tap(find.widgetWithText(ChoiceChip, localization.tracks));
    await tester.pumpAndSettle();
    expect(tester.widget<SortMenu>(menu).selected, MusicSort.original);
    expect(tester.widget<SortMenu>(menu).options, contains(MusicSort.durationAsc));
    await tester.tap(find.widgetWithText(ChoiceChip, localization.all));
    await tester.pumpAndSettle();
    expect(tester.widget<SortMenu>(menu).selected, MusicSort.titleAsc);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await _selectSortOption(tester, MusicSort.original);
    expect(titles(), native);
    expect(discovery.searchRows.map((row) => row.name), native);
    expect(provider.queries, calls);
    expect(provider.lookups, lookups);
    expect(tester.takeException(), isNull);
  });

  testWidgets('album and artist Play All are closed while artist single selection is radio', (tester) async {
    final discovery = model([CountingProvider('SC')]);
    addTearDown(discovery.dispose);
    final album = discovery.entryFor(MusicItem(kind: MusicKind.album,
      name: 'Fixture album', links: {'SC': 'https://soundcloud.com/fixture/sets/album'}));
    album.snapshot = {'tracks': [
      {'name': 'Track Z', 'links': {'SC': 'https://soundcloud.com/fixture/track-z'}},
      {'name': 'Track A', 'links': {'SC': 'https://soundcloud.com/fixture/track-a'}},
    ]};
    var relatedCalls = 0;
    ProviderContainer makeContainer() => ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(discovery),
      navigationProvider.overrideWithValue(const TuneHubRouter()),
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((_) async => media([format('251')])),
      playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
      relatedTracksLoaderProvider.overrideWithValue((_, _, _, _, _) async {
        relatedCalls++;
        return [];
      }),
    ]);
    var container = makeContainer();
    var disposed = false;
    addTearDown(() { if (!disposed) container.dispose(); });
    Widget harness(DetailEntry entry) => UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: DetailScreen(entry: entry),
      ),
    );
    await tester.pumpWidget(harness(album));
    await tester.pumpAndSettle();
    final play = find.byKey(const Key('hero-play-album'));
    await _revealDetail(tester, play);
    await tester.tap(play);
    await tester.pumpAndSettle();
    MusicQueue queue() => container.read(musicQueueProvider);
    Future<void> settlePlayback() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (container.read(playbackControllerProvider).phase == PlaybackPhase.active) break;
      }
      await tester.pumpAndSettle();
      expect(container.read(playbackControllerProvider).phase, PlaybackPhase.active);
    }
    await settlePlayback();
    expect(queue().current!.item.name, 'Track Z');
    expect(queue().upcoming.single.item.name, 'Track A');
    expect(queue().autoplay, isFalse);
    expect(relatedCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    container = makeContainer();
    final artist = discovery.entryFor(MusicItem(kind: MusicKind.artist,
      name: 'Fixture artist', links: {'SC': 'https://soundcloud.com/fixture'}));
    artist.snapshot = {'tracks': [
      {'name': 'Artist Track Z', 'links': {'SC': 'https://soundcloud.com/fixture/artist-track-z'}},
      {'name': 'Artist Track A', 'links': {'SC': 'https://soundcloud.com/fixture/artist-track-a'}},
    ]};
    await tester.pumpWidget(harness(artist));
    await tester.pumpAndSettle();
    expect(play, findsNothing);
    final artistRow = find.widgetWithText(ItemTile, 'Artist Track A');
    await _revealDetail(tester, artistRow);
    expect(find.descendant(of: artistRow, matching: find.byTooltip('Play Artist Track A')), findsOneWidget);
    expect(find.descendant(of: artistRow, matching: find.byTooltip('Item actions')), findsOneWidget);
    await tester.tap(find.descendant(of: artistRow, matching: find.text('Artist Track A')));
    await tester.pumpAndSettle();
    await settlePlayback();
    expect(queue().current!.item.name, 'Artist Track A');
    expect(queue().upcoming, isEmpty);
    expect(queue().previous, isEmpty);
    expect(queue().autoplay, isTrue);
    expect(relatedCalls, 1);
    final all = find.byKey(const Key('artist-play-all'));
    await _revealDetail(tester, all);
    await tester.tap(all);
    await tester.pumpAndSettle();
    expect(queue().current!.item.name, 'Artist Track Z');
    expect(queue().upcoming.single.item.name, 'Artist Track A');
    expect(queue().autoplay, isFalse);
    expect(relatedCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    disposed = true;
    await tester.pumpAndSettle();
  });

  testWidgets('artist local filter composes with sort without provider operations', (tester) async {
    final provider = CountingProvider('Spotify');
    final discovery = model([provider]);
    addTearDown(discovery.dispose);
    final entry = discovery.entryFor(MusicItem(kind: MusicKind.artist,
      name: 'Artist', links: {'Spotify': 'https://example.test/artist'}));
    entry.snapshot = {
      'tracks': [
        for (final title in ['Song Z', 'Other', 'Song A'])
          {'name': title, 'links': {'Spotify': 'https://example.test/$title'}},
      ],
    };
    await tester.pumpWidget(_detailHarness(discovery, entry));
    await tester.pumpAndSettle();
    final filter = find.byKey(const Key('artist-catalog-filter'));
    await _revealDetail(tester, filter);
    await tester.enterText(filter, 'Song');
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    // First verify the fixture actually produces the intended catalog.
    final filtered = entry.rows(MusicKind.track).where((row) =>
        row.releaseType == ReleaseType.track &&
        matchesLoadedCatalog(row, 'Song', discovery.enabled));
    expect(filtered.map((row) => row.name), ['Song Z', 'Song A']);
    // Compare the value, not ValueKey's reified generic type: the production
    // section record includes ReleaseType?, even when its value is track.
    final menu = find.byWidgetPredicate(
      (widget) {
        final key = widget.key;
        return widget is SortMenu && key is ValueKey<Object> &&
            key.value == ('catalog-sort', (MusicKind.track, false, ReleaseType.track));
      },
      description: 'artist track catalog sort menu',
    );
    await _revealDetail(tester, menu);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await _selectSortOption(tester, MusicSort.titleAsc);
    // Selecting a sort intentionally returns to the top of the detail view.
    // Re-materialize the lazy sort header and rows before checking the result.
    await _revealDetail(tester, menu);
    expect(tester.widget<SortMenu>(menu).selected, MusicSort.titleAsc);
    final first = find.widgetWithText(ItemTile, 'Song A');
    final second = find.widgetWithText(ItemTile, 'Song Z');
    await _revealDetail(tester, first);
    await _revealDetail(tester, second);
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    expect(tester.getTopLeft(first).dy, lessThan(tester.getTopLeft(second).dy));
    expect(find.widgetWithText(ItemTile, 'Other'), findsNothing);
    expect(entry.rows(MusicKind.track).map((row) => row.name), ['Song Z', 'Other', 'Song A']);
    expect(provider.queries, isEmpty);
    expect(provider.lookups, 0);
    expect(provider.identitySearches, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('live locale changes retain the search session and do not query again',
      (tester) async {
    final provider = CountingProvider('Spotify');
    final discovery = model([provider]);
    discovery.updateSettings(languageTag: 'en');
    await tester.pumpWidget(MusicApp(discovery: discovery));
    await tester.pumpAndSettle();
    expect(find.byType(TuneHubLogo), findsOneWidget); // Sidebar only.
    expect(find.byTooltip('Search history'), findsOneWidget);
    final field = find.byKey(const Key('search-field'));
    await tester.enterText(field, 'test track');
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
    final calls = List<String>.of(provider.queries);
    expect(calls, isNotEmpty);
    final lookups = provider.lookups;
    final identitySearches = provider.identitySearches;
    discovery.updateSettings(languageTag: 'fa');
    await tester.pumpAndSettle();
    expect(Directionality.of(tester.element(field)), TextDirection.rtl);
    expect(discovery.query, 'test track');
    expect(tester.widget<TextField>(field).controller?.text, 'test track');
    expect(provider.queries, calls);
    expect(provider.lookups, lookups);
    expect(provider.identitySearches, identitySearches);
    discovery.updateSettings(languageTag: 'en');
    await tester.pumpAndSettle();
    expect(Directionality.of(tester.element(field)), TextDirection.ltr);
    expect(provider.queries, calls);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'resizing a 500-track catalog keeps the visible anchor and builds only nearby tiles',
    (tester) async {
      final discovery = model([]);
      addTearDown(discovery.dispose);
      final entry = discovery.entryFor(
        MusicItem(
          kind: MusicKind.artist,
          name: 'Artist',
          links: {'Spotify': 'https://example.test/profile'},
        ),
      );
      entry.snapshot = {
        'tracks': [
          for (var i = 0; i < 500; i++)
            {
              'name': 'Track $i',
              'links': {'Spotify': 'https://example.test/track/$i'},
            },
        ],
      };
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 840);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        _detailHarness(discovery, entry),
      );
      await tester.pumpAndSettle();
      final projected = entry.rows(MusicKind.track);
      expect(projected, hasLength(500));
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      position.jumpTo(12000);
      await tester.pumpAndSettle();
      final visible = find.byType(ItemTile).hitTestable();
      final anchor = tester.widget<ItemTile>(visible.at(2)).item.name;
      final anchorFinder = find.widgetWithText(ItemTile, anchor).hitTestable();
      final anchorY = tester.getTopLeft(anchorFinder).dy;
      final wideBuilt = find.byType(ItemTile).evaluate().length;
      tester.view.physicalSize = const Size(540, 790);
      await tester.pumpAndSettle();
      final narrowBuilt = find.byType(ItemTile).evaluate().length;
      expect(
        find.widgetWithText(ItemTile, anchor).hitTestable(),
        findsOneWidget,
      );
      // The same identity and visual pixel offset matter, not the raw index.
      expect(tester.getTopLeft(anchorFinder).dy, closeTo(anchorY, 2));
      expect(entry.rows(MusicKind.track), same(projected));
      expect(wideBuilt, lessThan(32));
      expect(narrowBuilt, lessThan(32));
      expect(tester.takeException(), isNull);
      debugPrint(
        'CATALOG_RESIZE rows=500 wide_tiles=$wideBuilt narrow_tiles=$narrowBuilt offset=${position.pixels}',
      );
    },
  );

  testWidgets(
    'pagination leaves the current artist track anchor and navigation intact',
    (tester) async {
      final provider = LongCatalog();
      final discovery = model([provider]);
      addTearDown(discovery.dispose);
      final entry = discovery.open(
        MusicItem(
          kind: MusicKind.artist,
          name: 'Artist',
          links: {'Spotify': GrowingCatalog.artist.url},
        ),
      );
      await tester.pumpWidget(
        _detailHarness(discovery, entry),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ItemTile).evaluate().length, lessThan(50));
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -900));
      await tester.pumpAndSettle();
      final originalOrder = entry
          .rows(MusicKind.track)
          .map((row) => row.name)
          .toList();
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      final before = position.pixels;
      final visible = find.byType(ItemTile).hitTestable().first;
      final anchor = (tester.widget<ItemTile>(visible)).item.name;
      for (var i = 0; i < 2; i++) {
        await entry.load(more: true);
        await tester.pumpAndSettle();
        expect(position.pixels, before);
        expect(
          find.widgetWithText(ItemTile, anchor).hitTestable(),
          findsOneWidget,
        );
      }
      expect(
        entry.rows(MusicKind.track).take(50).map((row) => row.name),
        originalOrder,
      );
      expect(entry.rows(MusicKind.track).map((row) => row.name).skip(50), [
        'New track 1',
        'New track 2',
      ]);
      await tester.tap(find.widgetWithText(ItemTile, anchor).hitTestable());
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(position.pixels, before);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'fast detail metadata renders while another known page is pending',
    (tester) async {
      final fast = CountingProvider('Spotify');
      final slow = DelayedDetail('SC');
      final discovery = model([fast, slow]);
      addTearDown(discovery.dispose);
      final entry = discovery.open(
        MusicItem(
          kind: MusicKind.track,
          name: 'Song',
          links: {'Spotify': fast.hit('Song').url, 'SC': slow.hit('Song').url},
        ),
      );
      await tester.pumpWidget(
        _detailHarness(discovery, entry),
      );
      await tester.pump();
      expect(entry.loading, isTrue);
      expect((entry.snapshot!['sources'] as Map).keys, ['Spotify:Song']);
      expect((entry.snapshot!['providers'] as Map)['SC']['status'], 'pending');
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      slow.response.complete(SourceDetail(slow.hit('Song')));
      await tester.pumpAndSettle();
      expect(
        (entry.snapshot!['sources'] as Map).keys,
        containsAll(['Spotify:Song', 'SC:Song']),
      );
      expect(entry.loading, isFalse);
      expect(fast.identitySearches + slow.identitySearches, 0);
    },
  );

  test('incremental rows preserve slots, aliases and explicit splits', () {
    Json row(
      String name,
      Map<String, String> links, {
      Map<String, List<String>>? alternatives,
    }) => {'name': name, 'links': links, 'alternatives': ?alternatives};
    final before = [
      row('First', {'SC': 'first'}),
      row('Second', {'Spotify': 'second'}),
    ];
    final after = reconcileRows(before, [
      row('New', {'Spotify': 'new'}),
      row('Second updated', {'Spotify': 'second'}),
      row('First updated', {'SC': 'first', 'Spotify': 'other'}),
    ]);
    expect(after.map((item) => item['name']), [
      'First updated',
      'Second updated',
      'New',
    ]);
    final merged = reconcileRows(after, [
      row('Combined', {'Spotify': 'second', 'SC': 'first'}),
      row('New', {'Spotify': 'new'}),
    ]);
    expect((merged.first['alternatives'] as Map)['Spotify'], ['other']);
    final split = reconcileRows(merged, [
      row('Separate', {'SC': 'first'}),
      row('New', {'Spotify': 'new'}),
      row(
        'Second',
        {'Spotify': 'second'},
        alternatives: {
          'Spotify': ['other'],
        },
      ),
    ]);
    expect(split.first['links'], {'SC': 'first'});
    expect(split.last['links'], {'Spotify': 'second'});
    expect(split.last['alternatives'], {
      'Spotify': ['other'],
    });
  });

  testWidgets('all providers disabled sends no requests', (tester) async {
    final providers = platforms.map(CountingProvider.new).toList();
    final discovery = model(providers);
    discovery.updateSettings(active: {});
    await tester.pumpWidget(MusicApp(discovery: discovery));
    await tester.enterText(find.byKey(const Key('search-field')), 'Song');
    await tester.pumpAndSettle();
    await discovery
        .open(
          MusicItem(
            kind: MusicKind.track,
            name: 'Song',
            links: {
              for (final provider in providers)
                provider.platform: provider.hit('Song').url,
            },
          ),
        )
        .load();
    expect(providers.expand((provider) => provider.queries), isEmpty);
    expect(
      providers.map((provider) => provider.lookups + provider.identitySearches),
      everyElement(0),
    );
  });

  testWidgets('detail scroll storage survives rebuilding an expansion tile', (
    tester,
  ) async {
    final discovery = model([]);
    addTearDown(discovery.dispose);
    final entry = discovery.open(
      MusicItem(
        kind: MusicKind.artist,
        name: 'Artist',
        links: const {'Spotify': 'https://example.test/artist'},
        source: const {
          'alternatives': {
            'Spotify': ['https://example.test/alternate'],
          },
        },
      ),
    );
    entry.snapshot = {
      'tracks': List.generate(
        50,
        (i) => {
          'name': 'Track $i',
          'links': {'Spotify': 'https://example.test/track/$i'},
        },
      ),
    };
    await tester.pumpWidget(
      _detailHarness(discovery, entry),
    );
    await tester.pumpAndSettle();
    final expansion = find.byKey(PageStorageKey(('detail-versions', entry.key)));
    final tile = find.descendant(of: expansion, matching: find.text('Alternate versions'));
    final alternate = find.text('https://example.test/alternate');
    await _revealDetail(tester, tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(alternate, findsOneWidget);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(alternate, findsNothing);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(alternate, findsOneWidget);

    // Move the outer viewport beyond the lazy header's cache, then return
    // to its saved pixel offset instead of assuming inverse drag distances.
    final position = tester.state<ScrollableState>(_detailScrollable()).position;
    final before = position.pixels;
    position.jumpTo((before + 1800).clamp(
        position.minScrollExtent, position.maxScrollExtent).toDouble());
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(before));
    expect(tile.hitTestable(), findsNothing);
    position.jumpTo(before);
    await tester.pumpAndSettle();
    expect(position.pixels, closeTo(before, 1));
    await _revealDetail(tester, tile);
    expect(tile, findsOneWidget);
    // PageStorage restores the expansion, including its child content.
    expect(alternate, findsOneWidget);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(alternate, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'rapid typing suppresses stale results and opens an existing result',
    (tester) async {
      final provider = CountingProvider('Spotify');
      final disabled = CountingProvider('SC');
      final discovery = model([provider, disabled]);
      discovery.updateSettings(active: {'Spotify'});
      await tester.pumpWidget(MusicApp(discovery: discovery));
      expect(find.byType(ListTile), findsNothing);
      final first = Completer<ProviderResult>();
      provider.pending['first'] = first;
      const field = Key('search-field');
      await tester.enterText(find.byKey(field), 'first');
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byKey(const Key('search-skeleton')), findsOneWidget);
      expect(find.byType(ItemTile), findsNothing);
      await tester.enterText(find.byKey(field), 'second');
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pumpAndSettle();
      expect(find.text('second'), findsWidgets);
      first.complete(ProviderResult([provider.hit('first')]));
      await tester.pumpAndSettle();
      expect(find.text('first'), findsNothing);

      await tester.tap(find.widgetWithText(ListTile, 'second'));
      await tester.pumpAndSettle();
      expect(provider.queries, ['first', 'second']);
      expect(provider.identitySearches, 0);
      expect(provider.lookups, 1);
      expect(disabled.queries, isEmpty);
      expect(disabled.lookups, 0);
      expect(disabled.identitySearches, 0);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'second'), findsOneWidget);
      await tester.tap(find.widgetWithText(ListTile, 'second'));
      await tester.pumpAndSettle();
      expect(provider.lookups, 1);
    },
  );

  testWidgets(
    'shows early hits in RTL and retains them after another provider fails',
    (tester) async {
      final fast = CountingProvider('Spotify');
      final slow = CountingProvider('SC');
      final pending = Completer<ProviderResult>();
      slow.pending['آهنگ'] = pending;
      final discovery = model([fast, slow]);
      discovery.updateSettings(languageTag: 'fa');
      await tester.pumpWidget(MusicApp(discovery: discovery));
      final field = find.byKey(const Key('search-field'));
      expect(Directionality.of(tester.element(field)), TextDirection.rtl);
      await tester.enterText(field, 'آهنگ');
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump();
      expect(find.widgetWithText(ListTile, 'آهنگ'), findsOneWidget);
      expect(discovery.searching, true);
      pending.completeError(StateError('Network unavailable'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'آهنگ'), findsOneWidget);
      expect(discovery.search?.providers['SC']?['status'], 'error');
      expect(find.byType(CatalogSkeleton), findsNothing);
      expect(find.byKey(const Key('search-partial')), findsOneWidget);
      final fastQueries = fast.queries.length;
      final slowQueries = slow.queries.length;
      discovery.updateSettings(languageTag: 'en');
      await tester.pumpAndSettle();
      expect(Directionality.of(tester.element(field)), TextDirection.ltr);
      expect(tester.widget<TextField>(field).controller!.text, 'آهنگ');
      expect(find.widgetWithText(ListTile, 'آهنگ'), findsOneWidget);
      expect(fast.queries.length, fastQueries);
      expect(slow.queries.length, slowQueries);
    },
  );

  testWidgets('retry keeps usable search rows while providers refresh', (tester) async {
    final fast = CountingProvider('Spotify');
    final slow = CountingProvider('SC');
    final first = Completer<ProviderResult>();
    slow.pending['Song'] = first;
    final discovery = model([fast, slow]);
    // MusicApp owns and disposes the Discovery session on unmount.
    discovery.updateSettings(languageTag: 'en');
    await tester.pumpWidget(MusicApp(discovery: discovery));
    await tester.enterText(find.byKey(const Key('search-field')), 'Song');
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump();
    first.completeError(StateError('fixture offline'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ItemTile, 'Song'), findsOneWidget);
    final second = Completer<ProviderResult>();
    slow.pending['Song'] = second;
    await tester.tap(find.descendant(of: find.byKey(const Key('search-partial')),
        matching: find.byType(TextButton)));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.widgetWithText(ItemTile, 'Song'), findsOneWidget);
    expect(find.byType(CatalogSkeleton), findsNothing);
    expect(discovery.searching, isTrue);
    // Successful search results are reused by the existing bounded cache.
    expect(fast.queries, ['Song']);
    expect(slow.queries, ['Song', 'Song']);
    second.completeError(StateError('fixture offline'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ItemTile, 'Song'), findsOneWidget);
    expect(find.byKey(const Key('search-partial')), findsOneWidget);
    expect(discovery.searching, isFalse);
  });

  test(
    'pagination reuses identity and retains previously visible tracks',
    () async {
      final provider = GrowingCatalog();
      final discovery = model([provider]);
      addTearDown(discovery.dispose);
      final entry = discovery.open(
        MusicItem(
          kind: MusicKind.artist,
          name: 'Artist',
          links: {'Spotify': GrowingCatalog.artist.url},
        ),
      );
      await entry.load();
      expect(entry.rows(MusicKind.track).map((row) => row.name), ['First']);
      expect(entry.canExpand, true);
      final previousRequests = provider.lookups;
      await entry.load(more: true);
      expect(entry.rows(MusicKind.track).map((row) => row.name), [
        'First',
        'Second',
      ]);
      expect(provider.identitySearches, 0);
      expect(provider.queries, isEmpty);
      expect(provider.lookups, previousRequests + 1);
    },
  );

  test(
    'opening a complete album from a live catalog reuses the tracklist and metadata',
    () async {
      final provider = GrowingCatalog();
      final discovery = model([provider]);
      addTearDown(discovery.dispose);
      final artist = discovery.open(
        MusicItem(
          kind: MusicKind.artist,
          name: 'Artist',
          links: {'Spotify': GrowingCatalog.artist.url},
        ),
      );
      await artist.load();
      final priorCalls = provider.lookups;
      final album = discovery.open(artist.rows(MusicKind.album).single);
      await album.load();
      expect(album.rows(MusicKind.track).single.name, 'First');
      expect(album.rows(MusicKind.artist).single.name, 'Artist');
      expect(provider.lookups, priorCalls);
      expect(provider.identitySearches, 0);
      expect(
        discovery.diagnostics.any(
          (row) => row['stage'] == 'album_catalog_sample_reused',
        ),
        true,
      );
    },
  );

  test(
    'known failed provider is retried directly, while other providers are reused',
    () async {
      final spotify = CountingProvider('Spotify');
      final sc = CountingProvider('SC')..offline = true;
      final discovery = model([spotify, sc]);
      addTearDown(discovery.dispose);
      final entry = discovery.open(
        MusicItem(
          kind: MusicKind.track,
          name: 'Song',
          links: {'Spotify': spotify.hit('Song').url, 'SC': sc.hit('Song').url},
        ),
      );
      await entry.load();
      expect(spotify.lookups, 1);
      expect(sc.lookups, 1);
      expect(sc.identitySearches, 0);
      expect(entry.retryableProviders, ['SC']);

      sc.offline = false;
      await entry.load(force: true, target: 'SC');
      expect(sc.lookups, 2);
      expect(spotify.lookups, 1);
      expect(sc.identitySearches, 0);
      expect(entry.item.links.keys, containsAll(['Spotify', 'SC']));

      discovery.updateSettings(active: {'Spotify'});
      await entry.load(force: true, target: 'SC');
      expect(sc.lookups, 2);
      expect(entry.item.links.containsKey('SC'), true);
    },
  );

  test(
    'expired persisted details are visible while refresh fails offline',
    () async {
      final repository = LocalRepository(MemoryIdentityCacheStore());
      final provider = CountingProvider('Spotify');
      final first = model([provider], repository: repository);
      final item = MusicItem(
        kind: MusicKind.track,
        name: 'Song',
        links: {'Spotify': provider.hit('Song').url},
      );
      final original = first.open(item);
      await original.load();
      await repository.write(Collection.settings, 'barrier', {});
      final disk = (await repository.read(Collection.catalog, original.key))!;
      await repository.write(Collection.catalog, original.key, {
        ...disk,
        'saved_ms': DateTime.now()
            .subtract(const Duration(minutes: 30))
            .millisecondsSinceEpoch,
      });
      first.dispose();

      final offline = CountingProvider('Spotify')..offline = true;
      final restored = model([offline], repository: repository);
      addTearDown(restored.dispose);
      final entry = restored.open(item);
      var shownDuringRefresh = false;
      entry.addListener(() {
        if (entry.loading && entry.snapshot != null) shownDuringRefresh = true;
      });
      await entry.load();
      expect(shownDuringRefresh, true);
      expect(offline.lookups, 1);
      expect(entry.cached, true);
      expect(entry.item.links['Spotify'], item.links['Spotify']);
      expect(entry.error, isNotNull);
    },
  );

  testWidgets('starts providers in priority order without serializing them', (
    tester,
  ) async {
    final starts = <String>[];
    final spotify = OrderedProvider('Spotify', starts);
    final sc = OrderedProvider('SC', starts);
    final pending = Completer<ProviderResult>();
    sc.pending['Song'] = pending;
    final discovery = model([spotify, sc]);
    discovery.updateSettings(order: ['SC', 'Spotify', 'YM', 'Y']);
    await tester.pumpWidget(MusicApp(discovery: discovery));
    await tester.enterText(find.byKey(const Key('search-field')), 'Song');
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump();
    expect(starts, ['SC', 'Spotify']);
    expect(find.widgetWithText(ListTile, 'Song'), findsOneWidget);
    expect(discovery.searching, true);
    pending.complete(const ProviderResult([]));
    await tester.pumpAndSettle();
    expect(discovery.searching, false);
  });

  test(
    'persists a negative identity lookup independently of catalog freshness',
    () async {
      final repository = LocalRepository(MemoryIdentityCacheStore());
      final provider = CountingProvider('Spotify');
      final absent = CountingProvider('SC');
      final first = model([provider, absent], repository: repository);
      final item = MusicItem(
        kind: MusicKind.track,
        name: 'Song',
        links: {'Spotify': provider.hit('Song').url},
      );
      final entry = first.open(item);
      await entry.load();
      expect(absent.identitySearches, 1);
      await repository.write(Collection.settings, 'barrier', {});
      final saved = (await repository.read(Collection.catalog, entry.key))!;
      await repository.write(Collection.catalog, entry.key, {
        ...saved,
        'saved_ms': DateTime.now()
            .subtract(const Duration(minutes: 30))
            .millisecondsSinceEpoch,
      });
      first.dispose();

      final replacement = CountingProvider('SC');
      final next = model([
        CountingProvider('Spotify'),
        replacement,
      ], repository: repository);
      addTearDown(next.dispose);
      final reopened = next.open(item);
      await reopened.load();
      expect(replacement.identitySearches, 0);
      await reopened.load(force: true);
      expect(replacement.identitySearches, 1);
    },
  );

  test(
    'settings use the dedicated preferences store and read legacy settings',
    () async {
      final catalogs = MemoryIdentityCacheStore();
      final preferences = MemoryIdentityCacheStore();
      final repository = LocalRepository(catalogs, preferences: preferences);
      await catalogs.write('v1:settings:providers', {
        'enabled': ['SC'],
      });
      expect(await repository.read(Collection.settings, 'providers'), {
        'enabled': ['SC'],
      });
      await repository.write(Collection.settings, 'providers', {
        'enabled': ['YM'],
      });
      expect(await preferences.read('v1:settings:providers'), {
        'enabled': ['YM'],
      });
      expect(await repository.read(Collection.settings, 'providers'), {
        'enabled': ['YM'],
      });
    },
  );

  test('reordering and theme round-trip through local settings', () async {
    final repo = LocalRepository(MemoryIdentityCacheStore());
    final first = model([CountingProvider('Spotify')], repository: repo);
    first.updateSettings(
      order: ['Spotify', 'YM', 'Y', 'SC'],
      active: {'Spotify', 'YM'},
      mode: ThemeMode.dark,
      languageTag: 'fa',
    );
    await repo.write(Collection.settings, 'barrier', {});
    first.dispose();

    final second = model([CountingProvider('Spotify')], repository: repo);
    addTearDown(second.dispose);
    await second.restore();
    expect(second.priority, ['Spotify', 'YM', 'Y', 'SC']);
    expect(second.enabled, {'Spotify', 'YM'});
    expect(second.theme, ThemeMode.dark);
    expect(second.localeTag, 'fa');
  });

  test(
    'concurrent detail opens coalesce and a new session serves saved content offline',
    () async {
      final store = MemoryIdentityCacheStore();
      final repository = LocalRepository(store);
      final provider = CountingProvider('Spotify');
      final discovery = model([provider], repository: repository);
      final item = MusicItem.fromRow(MusicKind.track, {
        'name': 'Song',
        'links': {'Spotify': provider.hit('Song').url},
      });
      final first = discovery.open(item);
      expect(discovery.open(item), same(first));
      await first.load();
      expect(provider.lookups, 1);
      expect(provider.queries, isEmpty);
      expect(provider.identitySearches, 0);
      expect(
        discovery.diagnostics.any(
          (event) => event['stage'] == 'detail_coalesced',
        ),
        true,
      );
      await repository.write(Collection.settings, 'barrier', {});
      discovery.dispose();

      final offline = CountingProvider('Spotify')..offline = true;
      final restored = model([offline], repository: repository);
      addTearDown(restored.dispose);
      final entry = restored.open(item);
      await entry.load();
      expect(entry.snapshot, isNotNull);
      expect(entry.cached, true);
      expect(offline.lookups, 0);
    },
  );
}
