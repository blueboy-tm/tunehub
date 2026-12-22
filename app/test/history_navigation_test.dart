import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/app/router.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/history/application/listening_history_controller.dart';
import 'package:tunehub_app/features/history/application/recently_viewed_controller.dart';
import 'package:tunehub_app/features/history/domain/listening_event.dart';
import 'package:tunehub_app/features/history/domain/listening_history_repository.dart';
import 'package:tunehub_app/features/history/presentation/listening_history_page.dart';
import 'package:tunehub_app/features/history/presentation/recently_viewed_page.dart';
import 'package:tunehub_app/features/search/presentation/search_home.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/navigation/adaptive_shell.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_core/tunehub_core.dart';

import 'playback_test.dart' show FakePolicy;

class _History extends Fake implements ListeningHistoryRepository {
  @override
  int get revision => 0;
  @override
  Future<ListeningHistory> read() async => ListeningHistory([]);
  @override
  Stream<ListeningHistory> watch() => Stream.value(ListeningHistory([]));
}

void main() {
  testWidgets('recently viewed error retries the underlying history read', (tester) async {
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), []);
    addTearDown(session.dispose);
    var reads = 0;
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        discoveryProvider.overrideWithValue(session),
        recentlyViewedRecordsProvider.overrideWith((ref) async {
          if (++reads == 1) throw StateError('fixture unavailable');
          return [];
        }),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const RecentlyViewed(),
      ),
    ));
    await tester.pumpAndSettle();
    final l = AppLocalizations.of(tester.element(find.byType(RecentlyViewed)))!;
    expect(find.text(l.couldNotReadHistory), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, l.retry));
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(find.text(l.noRecentlyViewedItems), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'one history destination preserves both history views and search preview',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final session = Discovery(
        LocalRepository(MemoryIdentityCacheStore()),
        MemoryIdentityCacheStore(),
        [],
      );
      final item = MusicItem(
        kind: MusicKind.track,
        name: 'Recent fixture',
        links: {'SC': 'https://soundcloud.com/fixture/recent'},
      );
      final container = ProviderContainer(
        overrides: [
          discoveryProvider.overrideWithValue(session),
          navigationProvider.overrideWithValue(const TuneHubRouter()),
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          recentlyViewedProvider.overrideWithValue(AsyncData([item])),
          listeningHistoryRepositoryProvider.overrideWithValue(_History()),
        ],
      );
      addTearDown(session.dispose);
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: AdaptiveShell(
              search: (_) => SearchHome(
                history: const [],
                onSearch: (_) {},
                onFocusSearch: () {},
              ),
              recent: (_) => const RecentlyViewed(),
              library: (_) => const Scaffold(body: Text('Library fixture')),
              settings: (_) => const Scaffold(body: Text('Settings fixture')),
              player: const SizedBox.shrink(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Recent fixture'), 200);
      expect(find.text('Recent fixture'), findsOneWidget);
      expect(find.text('View all'), findsNothing);
      final nav = find.byType(NavigationBar);
      final bar = tester.widget<NavigationBar>(nav);
      final index = bar.destinations.cast<NavigationDestination>().indexWhere(
        (entry) => entry.label == 'Recently viewed',
      );
      expect(index, greaterThanOrEqualTo(0));
      bar.onDestinationSelected!(index);
      await tester.pumpAndSettle();
      expect(find.byType(RecentlyViewed), findsOneWidget);
      expect(find.text('Recent fixture'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Listening history'));
      await tester.pumpAndSettle();
      expect(find.byType(ListeningHistoryPage), findsOneWidget);
      expect(find.text('Clear history'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(RecentlyViewed), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
