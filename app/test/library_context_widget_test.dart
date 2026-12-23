import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/discovery/presentation/detail_page.dart';
import 'package:tunehub_app/features/history/application/listening_history_controller.dart';
import 'package:tunehub_app/features/history/domain/listening_event.dart';
import 'package:tunehub_app/features/history/domain/listening_history_repository.dart';
import 'package:tunehub_app/features/library/application/playlists_controller.dart';
import 'package:tunehub_app/features/library/application/local_track_attachments.dart';
import 'package:tunehub_app/features/library/domain/local_track_attachment.dart';
import 'package:tunehub_app/features/library/domain/local_track_reference.dart';
import 'package:tunehub_app/features/media_extraction/domain/extracted_media.dart';
import 'package:tunehub_app/features/library/application/saved_items_controller.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/library/domain/personal_playlist.dart';
import 'package:tunehub_app/features/library/domain/playlist_repository.dart';
import 'package:tunehub_app/features/library/presentation/library_page.dart';
import 'package:tunehub_app/features/library/presentation/playlists_page.dart';
import 'package:tunehub_app/features/recommendations/application/related_tracks.dart';
import 'package:tunehub_app/features/search/presentation/search_result_sections.dart';
import 'package:tunehub_app/shared/domain/catalog_sort.dart';
import 'package:tunehub_app/shared/widgets/catalog_anchor.dart';
import 'package:tunehub_app/features/playback/application/music_queue.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/widgets/collection_tile.dart';
import 'package:tunehub_app/shared/widgets/item_actions.dart';
import 'package:tunehub_core/tunehub_core.dart';

import 'playback_test.dart' show FakeBackend, format, media;

LibraryEntry _saved(
  int id,
  MusicKind kind,
  String name,
  String page, {
  String provider = 'SC',
}) => LibraryEntry(
  id: id,
  reference: LibraryReference(kind, provider, page),
  name: name,
  artists: kind == MusicKind.artist ? const [] : const ['Fixture artist'],
  addedAt: DateTime.utc(2026, 1, 1).add(Duration(days: id)),
);

final _album = _saved(
  101,
  MusicKind.album,
  'Fixture release',
  'https://soundcloud.com/fixture/sets/release',
);
final _artist = _saved(
  102,
  MusicKind.artist,
  'Fixture artist',
  'https://soundcloud.com/fixture',
);
final _tracks = List.generate(
  36,
  (i) => _saved(
    i + 1,
    MusicKind.track,
    'Recording ${(i + 1).toString().padLeft(2, '0')}',
    'https://soundcloud.com/fixture/track-$i',
  ),
);

class _Policy extends ProviderPolicyController {
  @override
  ProviderSelection build() => ProviderSelection(active: ['SC']);
}

class _Observer extends NavigatorObserver {
  int pushes = 0;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => pushes++;
}

class _PlaylistRepository implements PlaylistRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AttachmentsFixture extends LocalTrackAttachmentController {
  _AttachmentsFixture(this.value);
  final TrackAttachments value;
  @override
  Future<TrackAttachments> build() async => value;
}

class _EmptyHistory extends Fake implements ListeningHistoryRepository {
  @override
  int get revision => 0;
  @override
  Future<ListeningHistory> read() async => ListeningHistory([]);
  @override
  Stream<ListeningHistory> watch() => Stream.value(ListeningHistory([]));
}

class _Fixture {
  _Fixture(this.tester);
  final WidgetTester tester;
  final observer = _Observer();
  final screenshot = GlobalKey();
  final backends = <FakeBackend>[];
  int relatedCalls = 0;
  late ProviderContainer container;
  bool _disposed = false;

  void disposeContainer() {
    if (_disposed) return;
    _disposed = true;
    container.dispose();
  }

  Future<void> mount({
    List<LibraryEntry>? entries,
    TrackAttachments attachments = const {},
    Locale locale = const Locale('en'),
    TargetPlatform platform = TargetPlatform.android,
    double scale = 1,
    Brightness brightness = Brightness.dark,
    Widget body = const LibraryPage(),
    bool historyEnabled = false,
    List<PlaylistTrack> playlistTracks = const [],
  }) async {
    const captureFontPath = String.fromEnvironment('TUNEHUB_WIDGET_FONT');
    final theme = Brand.theme(brightness).copyWith(platform: platform);
    if (captureFontPath.isNotEmpty) {
      await tester.runAsync(() async {
        const rtlFont = String.fromEnvironment('TUNEHUB_WIDGET_RTL_FONT');
        final font = await File(
          locale.languageCode == 'fa' && rtlFont.isNotEmpty
              ? rtlFont
              : captureFontPath,
        ).readAsBytes();
        await (FontLoader(
          'MaterialIcons',
        )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
        await (FontLoader(
          'PreviewFont',
        )..addFont(Future.value(ByteData.sublistView(font)))).load();
        for (final (family, file) in [
          ('PhosphorRegular', 'Phosphor.ttf'),
          ('PhosphorFill', 'Phosphor-Fill.ttf'),
        ]) {
          await (FontLoader('packages/phosphor_icons/$family')..addFont(
                rootBundle.load('packages/phosphor_icons/lib/fonts/$file'),
              ))
              .load();
        }
      });
    }
    final session = Discovery(
      LocalRepository(MemoryIdentityCacheStore()),
      MemoryIdentityCacheStore(),
      [],
    );
    container = ProviderContainer(
      overrides: [
        discoveryProvider.overrideWithValue(session),
        if (historyEnabled) listeningHistoryRepositoryProvider.overrideWithValue(_EmptyHistory()),
        providerPolicyControllerProvider.overrideWith(_Policy.new),
        localTrackAttachmentsProvider.overrideWith(() => _AttachmentsFixture(attachments)),
        librarySnapshotProvider.overrideWith(
          (_) => Stream.value(
            LibrarySnapshot(
              nextId: 200,
              entries: entries ?? [..._tracks, _album, _artist],
            ),
          ),
        ),
        playlistRepositoryProvider.overrideWithValue(_PlaylistRepository()),
        playlistsProvider.overrideWith(
          (_) => Stream.value(
            PlaylistSnapshot(
              nextId: 200,
              playlists: [
                PersonalPlaylist(
                  id: 1,
                  name: 'Offline mix',
                  tracks: playlistTracks,
                  createdAt: DateTime.utc(2026),
                ),
              ],
            ),
          ),
        ),
        relatedTracksLoaderProvider.overrideWithValue((_, _, _, _, _) async {
          relatedCalls++;
          return [];
        }),
        playbackResolverProvider.overrideWithValue(
          (source) async => source.provider == localTrackProvider
              ? ExtractedMedia.localAudio(File('/unused/fixture.mp3'), extension: 'mp3')
              : media([format('251')]),
        ),
        playbackBackendFactoryProvider.overrideWithValue(() {
          final backend = FakeBackend();
          backends.add(backend);
          return backend;
        }),
      ],
    );
    addTearDown(() {
      disposeContainer();
      session.dispose();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: RepaintBoundary(
          key: screenshot,
          child: MaterialApp(
            locale: locale,
            debugShowCheckedModeBanner: false,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            navigatorObservers: [observer],
            theme: captureFontPath.isEmpty
                ? theme
                : theme.copyWith(
                    textTheme: theme.textTheme.apply(fontFamily: 'PreviewFont'),
                    primaryTextTheme: theme.primaryTextTheme.apply(
                      fontFamily: 'PreviewFont',
                    ),
                  ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: body,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> capture(String name) async {
    const folder = String.fromEnvironment('TUNEHUB_WIDGET_CAPTURES');
    if (folder.isEmpty) return;
    await tester.runAsync(() async {
      final boundary =
          screenshot.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(
          '$folder/$name.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }
}

Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(CollectionTile));
Finder _menu(String title) =>
    find.descendant(of: _row(title), matching: find.byTooltip('Item actions'));

Future<void> _viewport(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('Library uses one Add menu for link, local file and playlist actions', (tester) async {
    await _viewport(tester, const Size(390, 720));
    final fixture = _Fixture(tester);
    await fixture.mount();
    final menu = find.byKey(const Key('library-add-menu'));
    expect(menu, findsOneWidget);
    expect(find.text('Add by link'), findsNothing);
    expect(find.text('Import audio file'), findsNothing);
    expect(find.byTooltip('Create playlist'), findsNothing);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('Add by link'), findsOneWidget);
    expect(find.text('Import audio file'), findsOneWidget);
    expect(find.text('Create playlist'), findsOneWidget);
    await tester.tap(find.text('Add by link'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('track-url-resolve')), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create playlist'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AlertDialog, 'Create playlist'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(menu, findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Library opens on tracks and category switches retain independent viewport state',
    (tester) async {
      await _viewport(tester, const Size(390, 720));
      final fixture = _Fixture(tester);
      await fixture.mount(historyEnabled: true);
      expect(find.byTooltip('Listening history'), findsNothing);
      expect(find.byKey(const Key('open-download-manager')), findsOneWidget);
      expect(find.byTooltip('Offline storage'), findsNothing);
      expect(find.text('Recording 36'), findsOneWidget);
      expect(find.text('Your music, your way'), findsNothing);
      expect(find.text('Fixture release'), findsNothing);
      await fixture.capture('tunehub-library-mobile');
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -420));
      await tester.pumpAndSettle();
      final before = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!
          .offset;
      expect(before, greaterThan(200));
      await tester.tap(find.widgetWithText(ChoiceChip, 'Albums'));
      await tester.pumpAndSettle();
      expect(find.text('Fixture release'), findsOneWidget);
      expect(find.byType(SliverGrid), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Tracks'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CustomScrollView>(find.byType(CustomScrollView))
            .controller!
            .offset,
        closeTo(before, 1),
      );
      final playlists = find.widgetWithText(ChoiceChip, 'Playlists');
      await tester.ensureVisible(playlists);
      await tester.tap(playlists);
      await tester.pumpAndSettle();
      expect(find.text('Offline mix'), findsOneWidget);
      expect(fixture.observer.pushes, 1);
    },
  );

  testWidgets('search result starts a single-track radio context', (tester) async {
    final fixture = _Fixture(tester);
    final anchor = CatalogAnchor();
    addTearDown(anchor.dispose);
    final items = _tracks.take(3).map((entry) => entry.project({'SC'})!).toList();
    await fixture.mount(body: Scaffold(body: CustomScrollView(slivers: [
      SearchResultSection(kind: MusicKind.track,
        rows: [for (final (index, item) in items.indexed) CatalogSortRow(item, index, index)],
        width: 600, anchor: anchor, onViewMore: () {}),
    ])));
    await tester.tap(find.text(items[1].name));
    await tester.pumpAndSettle();
    final q = fixture.container.read(musicQueueProvider);
    expect(q.current!.item.name, items[1].name);
    expect(q.previous, isEmpty);
    expect(q.upcoming, isEmpty);
    expect(q.autoplay, isTrue);
    expect(fixture.relatedCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.disposeContainer();
  });

  testWidgets('playlist tap replaces radio with a closed slot queue', (tester) async {
    final fixture = _Fixture(tester);
    final tracks = _tracks.skip(3).take(3).toList();
    await fixture.mount(body: const PlaylistPage(id: 1),
      playlistTracks: [
        for (final entry in tracks)
          PlaylistTrack(LibrarySnapshot(nextId: 200, entries: [entry])),
      ]);
    final playback = fixture.container.read(playbackControllerProvider.notifier);
    await playback.playRelatedTrack(_tracks.last.project({'SC'})!);
    await tester.pumpAndSettle();
    expect(fixture.relatedCalls, 1);
    await tester.scrollUntilVisible(find.text(tracks[1].name), 120);
    await tester.tap(find.text(tracks[1].name));
    await tester.pumpAndSettle();
    final q = fixture.container.read(musicQueueProvider);
    expect(q.current!.item.name, tracks[1].name);
    expect(q.previous.single.item.name, tracks.first.name);
    expect(q.upcoming.single.item.name, tracks.last.name);
    expect(q.current!.playlistSlot?.playlistId, 1);
    expect(q.autoplay, isFalse);
    expect(fixture.relatedCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.disposeContainer();
  });

  testWidgets('only the chosen library row plays when three rows share a file', (tester) async {
    final local = 'tunehub-local:///${List.filled(64, '3').join()}';
    final standalone = _saved(101, MusicKind.track, 'Standalone copy', local,
        provider: localTrackProvider);
    final first = _tracks.first, second = _tracks[1];
    final fixture = _Fixture(tester);
    await fixture.mount(entries: [first, second, standalone], attachments: {
      first.reference.key: local, second.reference.key: local,
    });
    for (final selected in [first.name, second.name, standalone.name]) {
      await tester.tap(find.text(selected));
      await tester.pumpAndSettle();
      final visible = tester.widgetList<CollectionTile>(find.byType(CollectionTile));
      expect(visible.where((tile) => tile.current).map((tile) => tile.title), [selected]);
      final state = fixture.container.read(playbackControllerProvider);
      expect(state.request?.item.name, selected);
      expect(state.request?.source.url, local);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.disposeContainer();
    await tester.pumpAndSettle();
  });

  testWidgets(
    'track taps and menu Play use the filtered order and retain manual entries',
    (tester) async {
      final fixture = _Fixture(tester);
      await fixture.mount(entries: _tracks.take(12).toList());
      final manual = _tracks.last.project({'SC'})!;
      fixture.container.read(musicQueueProvider.notifier).add(manual);
      await tester.tap(find.byTooltip('Search your saved music'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Recording 0');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Recording 08'));
      await tester.pumpAndSettle();
      final q = fixture.container.read(musicQueueProvider);
      expect(q.current!.item.name, 'Recording 08');
      expect(q.mayRecommend, isFalse);
      expect(q.autoplay, isFalse);
      expect(q.previous.map((entry) => entry.item.name), [
        'Recording 10',
        'Recording 09',
      ]);
      expect(q.upcoming.first.item.name, manual.name);
      expect(q.upcoming.last.item.name, 'Recording 01');

      await tester.tap(_menu('Recording 09'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Play'));
      await tester.pumpAndSettle();
      final next = fixture.container.read(musicQueueProvider);
      expect(next.current!.item.name, 'Recording 09');
      expect(next.autoplay, isFalse);
      expect(next.upcoming.first.id, q.upcoming.first.id);
      expect(next.upcoming[1].item.name, 'Recording 08');

      await tester.pumpWidget(const SizedBox.shrink());
      fixture.disposeContainer();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'mobile menus lead with entity actions and disclose technical commands',
    (tester) async {
      final fixture = _Fixture(tester);
      await fixture.mount();
      await tester.tap(_menu('Recording 36'));
      await tester.pumpAndSettle();
      expect(find.text('Play next'), findsOneWidget);
      expect(find.text('View track details'), findsOneWidget);
      expect(find.text('Refresh details'), findsNothing);
      expect(find.text('View diagnostics'), findsNothing);
      await tester.tap(find.text('Advanced'));
      await tester.pumpAndSettle();
      expect(find.text('Refresh details'), findsOneWidget);
      expect(find.text('Play next'), findsNothing);
      Navigator.of(tester.element(find.text('Refresh details'))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Albums'));
      await tester.pumpAndSettle();
      await tester.tap(_menu('Fixture release'));
      await tester.pumpAndSettle();
      expect(find.text('View album'), findsOneWidget);
      expect(find.text('Play next'), findsNothing);
      Navigator.of(tester.element(find.text('View album'))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Artists'));
      await tester.pumpAndSettle();
      await tester.tap(_menu('Fixture artist'));
      await tester.pumpAndSettle();
      expect(find.text('View artist'), findsOneWidget);
      expect(find.text('View album'), findsNothing);
    },
  );

  testWidgets('desktop right-click opens a keyboard navigable anchored menu', (
    tester,
  ) async {
    await _viewport(tester, const Size(1120, 760));
    final fixture = _Fixture(tester);
    await fixture.mount(
      platform: TargetPlatform.macOS,
      brightness: Brightness.light,
    );
    await tester.tap(find.widgetWithText(ChoiceChip, 'Albums'));
    await tester.pumpAndSettle();
    await tester.tapAt(
      tester.getCenter(find.text('Fixture release')),
      buttons: kSecondaryMouseButton,
      kind: ui.PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(
      find.ancestor(
        of: _menu('Fixture release'),
        matching: find.byType(MenuAnchor),
      ),
      findsOneWidget,
    );
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('View album'), findsOneWidget);
    expect(find.text('Refresh details'), findsNothing);
    await fixture.capture('tunehub-library-desktop-menu');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('View album'), findsNothing);
  });

  testWidgets(
    'narrow Persian layout handles large type and unavailable saves',
    (tester) async {
      await _viewport(tester, const Size(320, 680));
      final unavailable = _saved(
        1,
        MusicKind.track,
        'قطعه ذخیره‌شده',
        'https://open.spotify.com/track/abcdefghijklmnopqrstuv',
        provider: 'Spotify',
      );
      final fixture = _Fixture(tester);
      await fixture.mount(
        entries: [unavailable],
        scale: 2,
        locale: const Locale('fa'),
      );
      final context = tester.element(find.byType(LibraryPage));
      final l = AppLocalizations.of(context)!;
      expect(Directionality.of(context), TextDirection.rtl);
      expect(find.text(unavailable.name), findsOneWidget);
      expect(
        tester.widget<CollectionTile>(_row(unavailable.name)).onTap,
        isNull,
      );
      expect(tester.takeException(), isNull);
      await fixture.capture('tunehub-library-persian');
      final albums = find.widgetWithText(ChoiceChip, l.albums);
      await tester.ensureVisible(albums);
      await tester.tap(albums);
      await tester.pumpAndSettle();
      expect(find.text(l.libraryEmpty), findsOneWidget);
    },
  );

  testWidgets(
    'track details keeps its prominent collection button separate from its menu',
    (tester) async {
      final item = _tracks.first.project({'SC'})!;
      final fixture = _Fixture(tester);
      await fixture.mount(
        body: Scaffold(
          body: ItemActions(item: item, origin: ItemActionOrigin.detail),
        ),
      );
      await tester.tap(find.byTooltip('Item actions'));
      await tester.pumpAndSettle();
      expect(find.text('Add to collection'), findsNothing);
      expect(find.text('Play next'), findsOneWidget);
      final old = _tracks.last.project({'SC'})!;
      fixture.container.read(musicQueueProvider.notifier).add(old);
      await tester.tap(find.text('Play next'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Item actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add to queue'));
      await tester.pumpAndSettle();
      final upcoming = fixture.container.read(musicQueueProvider).upcoming;
      expect(upcoming.map((entry) => entry.item.name), [
        item.name,
        old.name,
        item.name,
      ]);
      expect(upcoming.map((entry) => entry.id).toSet(), hasLength(3));
    },
  );

  testWidgets('opened artist with possible profiles retains advanced maintenance', (tester) async {
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), []);
    addTearDown(session.dispose);
    final item = MusicItem(kind: MusicKind.artist, name: 'Artist profile fixture',
      links: const {'SC': 'https://soundcloud.com/fixture'},
      matchStatus: 'possible_profiles', source: const {'match_status': 'possible_profiles'});
    final entry = session.entryFor(item);
    expect(entry.visibleItem?.matchStatus, 'possible_profiles');
    final fixture = _Fixture(tester);
    await fixture.mount(body: DetailScreen(entry: entry));
    await tester.tap(find.byTooltip('Item actions'));
    await tester.pumpAndSettle();
    expect(find.text('More options'), findsOneWidget);
    expect(find.text('Advanced'), findsOneWidget);
    await tester.tap(find.text('Advanced'));
    await tester.pumpAndSettle();
    expect(find.text('Refresh details'), findsOneWidget);
    expect(find.text('Resolve missing sources'), findsOneWidget);
    expect(entry.visibleItem?.matchStatus, 'possible_profiles');
  });

}
