import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/cache/application/cache_controller.dart';
import 'package:tunehub_app/features/cache/presentation/cache_screens.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/media_extraction/application/engine_update_providers.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/features/settings/data/settings_storage.dart';
import 'package:tunehub_app/features/settings/presentation/settings_page.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_core/tunehub_core.dart';

import 'engine_update_ui_test.dart' as engine;
import 'playback_test.dart' show FakeBackend, media, format, sc, track;

class _Updates extends EngineUpdatesController {
  @override
  Future<EngineUpdateState> build() async => engine.state();
}

class _CacheFixture extends CacheController {
  _CacheFixture(super.session);
  final clears = <CacheSelection>[];

  @override
  Future<CacheInspection> inspect() async => (
    usage: {for (final category in CacheCategory.values) category: (CacheUsage()
      ..entries = 2 ..bytes = 2048)},
    fileBytes: 1024 * 1024 * 3,
  );

  @override
  Future<void> clear(CacheSelection selection) async {
    clears.add(selection);
  }
}

Widget harness(ProviderContainer container, Widget child) => UncontrolledProviderScope(
  container: container,
  child: MaterialApp(locale: const Locale('en'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    home: child),
);

Future<void> reveal(WidgetTester tester, Finder finder, Key pageKey) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(finder, 120,
      scrollable: find.descendant(of: find.byKey(pageKey),
          matching: find.byType(Scrollable)).first);
  }
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('settings preserve priority and require consent to disable playing provider', (tester) async {
    PackageInfo.setMockInitialValues(appName: 'TuneHub',
      packageName: 'fixture.tunehub', version: '1.2.3', buildNumber: '42', buildSignature: '');
    await tester.binding.setSurfaceSize(const Size(900, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = LocalRepository(MemoryIdentityCacheStore(),
        preferences: MemoryIdentityCacheStore());
    final session = Discovery(repository, MemoryIdentityCacheStore(), []);
    final backend = FakeBackend();
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(session),
      engineUpdatesProvider.overrideWith(_Updates.new),
      engineInventoryProvider.overrideWith((ref) async => engine.inventory()),
      desktopRuntimeDownloaderProvider.overrideWithValue(null),
      playbackResolverProvider.overrideWithValue((_) async => media([format('251')])),
      playbackBackendFactoryProvider.overrideWithValue(() => backend),
    ]);
    addTearDown(session.dispose);
    addTearDown(container.dispose);
    await tester.pumpWidget(harness(container, const SettingsScreen()));
    await tester.pumpAndSettle();
    const page = PageStorageKey('settings-scroll');
    final l = AppLocalizations.of(tester.element(find.byType(SettingsScreen)))!;
    final spotify = find.byKey(const ValueKey(('provider-toggle', 'Spotify')));
    await reveal(tester, spotify, page);
    expect(find.descendant(of: spotify, matching: find.text(l.providerMetadataRole)), findsOneWidget);
    final up = find.byKey(const ValueKey(('provider-up', 'Spotify')));
    await reveal(tester, up, page);
    await tester.tap(up);
    await tester.pumpAndSettle();
    expect(container.read(providerPolicyControllerProvider).priority,
        ['YM', 'Spotify', 'Y', 'SC']);
    await repository.settled;
    expect((await SettingsStorage(repository).readPreferences())?.providers.priority,
        ['YM', 'Spotify', 'Y', 'SC']);
    final controller = container.read(playbackControllerProvider.notifier);
    await controller.playTrack(track('Track', {'SC': sc}));
    await tester.pumpAndSettle();
    final toggle = find.byKey(const ValueKey(('provider-toggle', 'SC')));
    await reveal(tester, toggle, page);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text(l.disablePlayingProvider('SoundCloud')), findsOneWidget);
    expect(backend.snapshot.playing, isTrue);
    await tester.tap(find.widgetWithText(TextButton, l.cancel));
    await tester.pumpAndSettle();
    expect(container.read(providerPolicyControllerProvider).enabled, contains('SC'));
    expect(backend.snapshot.playing, isTrue);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, l.confirm));
    await tester.pumpAndSettle();
    // Stream cancellation can complete on the real event loop in widget tests.
    for (var attempt = 0; attempt < 5 && !backend.disposed; attempt++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
    expect(container.read(providerPolicyControllerProvider).enabled, isNot(contains('SC')));
    expect(container.read(playbackControllerProvider).phase, PlaybackPhase.idle);
    expect(backend.disposed, isTrue);
    await reveal(tester, find.text(l.developerDiagnostics), page);
    expect(find.text(l.recentlyViewed), findsNothing);
    final build = find.text(l.appBuildVersion('1.2.3 (42)'));
    await reveal(tester, build, page);
    expect(build, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('storage measures categories separately and confirms destructive scope', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), []);
    final fixture = _CacheFixture(session);
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(session),
      cacheControllerProvider.overrideWithValue(fixture),
    ]);
    addTearDown(session.dispose);
    addTearDown(container.dispose);
    await tester.pumpWidget(harness(container, const StorageScreen()));
    await tester.pumpAndSettle();
    final l = AppLocalizations.of(tester.element(find.byType(StorageScreen)))!;
    expect(find.text('3.0 MiB'), findsOneWidget);
    final all = find.widgetWithText(FilledButton, l.clearAllCache);
    await tester.tap(all);
    await tester.pumpAndSettle();
    expect(fixture.clears, isEmpty);
    await tester.tap(find.widgetWithText(TextButton, l.cancel));
    await tester.pumpAndSettle();
    expect(fixture.clears, isEmpty);
    await tester.tap(find.widgetWithText(OutlinedButton, l.clearExpired));
    await tester.pumpAndSettle();
    expect(fixture.clears.single.expiredOnly, isTrue);
    expect(fixture.clears.single.provider, isNull);
    await tester.tap(all);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, l.clear));
    await tester.pumpAndSettle();
    expect(fixture.clears.last.expiredOnly, isFalse);
    expect(fixture.clears.last.categories, CacheCategory.values.toSet());
    expect(fixture.clears.last.provider, isNull);
    const page = PageStorageKey('storage-scroll');
    final advanced = find.byKey(const PageStorageKey('storage-advanced'));
    await reveal(tester, advanced, page);
    await tester.tap(find.descendant(of: advanced, matching: find.text(l.settingsAdvanced)));
    await tester.pumpAndSettle();
    final scope = find.byKey(const Key('cache-provider-scope'));
    await reveal(tester, scope, page);
    final dropdown = find.descendant(
      of: scope, matching: find.byType(DropdownButton<String>),
    );
    expect(find.descendant(
      of: scope, matching: find.byType(DropdownButtonFormField<String>),
    ), findsOneWidget);
    tester.widget<DropdownButton<String>>(dropdown).onChanged!('Spotify');
    await tester.pumpAndSettle();
    final category = find.byKey(const ValueKey(('cache-category', CacheCategory.catalog)));
    await reveal(tester, category, page);
    await tester.tap(category);
    await tester.pumpAndSettle();
    final selected = find.widgetWithText(FilledButton, l.clearSelected);
    await reveal(tester, selected, page);
    await tester.tap(selected);
    await tester.pumpAndSettle();
    expect(fixture.clears, hasLength(2));
    expect(find.textContaining(l.cacheClearScope('Spotify')), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, l.clear));
    await tester.pumpAndSettle();
    expect(fixture.clears.last.provider, 'Spotify');
    expect(fixture.clears.last.categories, {CacheCategory.catalog});
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('cache sizes use explicit binary units', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(locale: const Locale('en'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Builder(builder: (c) { context = c; return const SizedBox(); })));
    expect(cacheBytes(context, 0), '0 bytes');
    expect(cacheBytes(context, 1024), '1.0 KiB');
    expect(cacheBytes(context, 1024 * 1024), '1.0 MiB');
    expect(cacheBytes(context, 1024 * 1024 * 1024), '1.0 GiB');
  });
}
