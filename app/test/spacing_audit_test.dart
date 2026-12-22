import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/app/tunehub_app.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/app/router.dart';
import 'package:tunehub_app/features/discovery/presentation/detail_page.dart';
import 'package:tunehub_app/features/settings/presentation/settings_page.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:tunehub_app/features/media_extraction/application/engine_update_providers.dart';
import 'engine_update_ui_test.dart' as engine;
import 'package:tunehub_core/tunehub_core.dart';
import 'widget_test.dart' as fixtures;

void main() {
  for (final locale in ['en', 'fa']) {
    for (final (width, scale) in [
      (390.0, 1.0),
      (390.0, 1.4),
      (390.0, 2.0),
      (320.0, 1.4),
      (320.0, 2.0),
    ]) {
      testWidgets(
        'Search overview long labels $locale at width $width scale $scale',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 844);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final provider = fixtures.CountingProvider('Spotify');
          final response = Completer<ProviderResult>();
          provider.pending['Mix'] = response;
          final discovery = fixtures.model([provider]);
          discovery.updateSettings(active: {'Spotify'}, languageTag: locale);
          await tester.pumpWidget(MusicApp(discovery: discovery));
          await tester.enterText(find.byKey(const Key('search-field')), 'Mix');
          await tester.pump(const Duration(milliseconds: 60));
          final title = locale == 'fa'
              ? 'عنوان بسیار بلند برای آزمایش فاصله بین متن و تصویر'
              : 'An unusually long name that needs more than one line';
          response.complete(
            ProviderResult([
              for (var i = 0; i < 5; i++) ...[
                Hit(
                  kind: 'artists',
                  platform: 'Spotify',
                  id: 'artist$i',
                  title: '$title $i',
                  url: 'https://example.test/artist/$i',
                ),
                Hit(
                  kind: 'albums',
                  platform: 'Spotify',
                  id: 'release$i',
                  title: '$title album $i',
                  url: 'https://example.test/release/$i',
                  artists: ['Long artist title $i'],
                ),
                provider.hit('Long track title $i'),
              ],
            ]),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final scroll = find.byKey(
            const PageStorageKey<(String, String, MusicKind?, ReleaseType?)>((
              'search-scroll',
              'Mix',
              null,
              null,
            )),
          );
          final vertical = find.descendant(
            of: scroll,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Scrollable &&
                  axisDirectionToAxis(widget.axisDirection) == Axis.vertical,
            ),
          );
          expect(vertical, findsOneWidget);
          for (var i = 0; i < 6; i++) {
            await tester.drag(vertical, const Offset(0, -250));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          }
        },
      );
    }
  }
  for (final (width, scale, locale) in [
    (390.0, 1.4, 'en'),
    (390.0, 1.4, 'fa'),
    (320.0, 2.0, 'fa'),
  ]) {
    testWidgets('Artist tracks and release cards, $width $scale $locale', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 844);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final discovery = fixtures.model([fixtures.CountingProvider('Spotify')]);
      addTearDown(discovery.dispose);
      final title = locale == 'fa'
          ? 'عنوان بلند فارسی برای آزمایش چیدمان صفحه'
          : 'Very long recording and album title for the layout audit';
      final entry = discovery.entryFor(
        MusicItem(
          kind: MusicKind.artist,
          name: title,
          links: {'Spotify': 'https://open.spotify.com/artist/fixture'},
        ),
      );
      entry.snapshot = {
        'tracks': [
          for (var i = 0; i < 8; i++)
            {
              'name': '$title $i',
              'artists': [title],
              'links': {'Spotify': 'https://example.test/song$i'},
            },
        ],
        'albums': [
          for (var i = 0; i < 8; i++)
            {
              'name': '$title album $i',
              'release_type': 'album',
              'links': {'Spotify': 'https://example.test/album$i'},
            },
        ],
      };
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            discoveryProvider.overrideWithValue(discovery),
            navigationProvider.overrideWithValue(const TuneHubRouter()),
          ],
          child: MaterialApp(
            locale: Locale(locale),
            theme: Brand.theme(Brightness.dark),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: DetailScreen(entry: entry),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final scroll = find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first;
      final filter = find.byKey(const Key('artist-catalog-filter'));
      await tester.scrollUntilVisible(filter, 150, scrollable: scroll);
      await tester.pumpAndSettle();
      final l = AppLocalizations.of(tester.element(filter))!;
      final albums = find.widgetWithText(ChoiceChip, l.albums);
      await tester.scrollUntilVisible(
        find.text('$title 0'),
        100,
        scrollable: scroll,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final position = tester.state<ScrollableState>(scroll).position;
      position.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(albums, 60, scrollable: scroll);
      await tester.pumpAndSettle();
      expect(
        entry.rows(MusicKind.album).map((row) => row.releaseType),
        everyElement(ReleaseType.album),
      );
      expect(entry.rows(MusicKind.album), hasLength(8));
      // Invoke the visible chip callback so pinned header hit-testing doesn't
      // obscure this layout-only scenario.
      tester.widget<ChoiceChip>(albums).onSelected!(true);
      await tester.pumpAndSettle();
      // The category change can restore scroll offset and unmount its chips.
      final albumSection = find.byKey(
        const ValueKey(('artist-catalog', ReleaseType.album)),
      );
      await tester.scrollUntilVisible(
        find.text('$title album 0'),
        100,
        scrollable: scroll,
      );
      await tester.pumpAndSettle();
      expect(albumSection, findsOneWidget);
      if (width >= 360 && scale <= 1.5) {
        expect(find.byType(SliverGrid), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      for (var i = 0; i < 5; i++) {
        await tester.drag(scroll, const Offset(0, -250));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });
  }

  testWidgets('Persian settings remain within a narrow screen at 200 percent', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 680);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    PackageInfo.setMockInitialValues(
      appName: 'TuneHub',
      packageName: 'fixture.tunehub',
      version: '1.2.3',
      buildNumber: '42',
      buildSignature: '',
    );
    final discovery = fixtures.model([]);
    addTearDown(discovery.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          discoveryProvider.overrideWithValue(discovery),
          navigationProvider.overrideWithValue(const TuneHubRouter()),
          engineInventoryProvider.overrideWith(
            (ref) async => engine.inventory(),
          ),
          desktopRuntimeDownloaderProvider.overrideWithValue(null),
        ],
        child: MaterialApp(
          locale: const Locale('fa'),
          theme: Brand.theme(Brightness.dark),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final scroll = find
        .descendant(
          of: find.byKey(const PageStorageKey('settings-scroll')),
          matching: find.byType(Scrollable),
        )
        .first;
    expect(tester.takeException(), isNull);
    final pos = tester.state<ScrollableState>(scroll).position;
    for (var i = 0; i < 30 && pos.pixels < pos.maxScrollExtent; i++) {
      pos.jumpTo(
        (pos.pixels + pos.viewportDimension * .6).clamp(
          0.0,
          pos.maxScrollExtent,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    expect(pos.pixels, closeTo(pos.maxScrollExtent, 1));
  });
}
