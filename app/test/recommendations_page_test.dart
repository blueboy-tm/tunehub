import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/recommendations/application/for_you.dart';
import 'package:tunehub_app/features/recommendations/presentation/recommendations_page.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';

class ChartsFixture extends PublicMusicCharts {
  int calls = 0;
  @override
  Future<MusicChart?> fetch(String region) async {
    calls++;
    return region == 'IR'
        ? null
        : MusicChart(region, ChartSource.appleMusic, 'fixture date', [
            const ChartTrack(1, 'fixture', 'Chart song', 'Chart artist', null),
          ]);
  }
}

void main() {
  testWidgets(
    'explicit recommendation actions, chart unavailable and search handoff',
    (tester) async {
      final charts = ChartsFixture();
      var personalCalls = 0;
      String? selected;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            publicChartsProvider.overrideWithValue(charts),
            forYouLoaderProvider.overrideWithValue((queries, _) async {
              personalCalls++;
              expect(queries, ['fixture']);
              return [];
            }),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    selected = await Navigator.of(context).push<String>(
                      MaterialPageRoute(
                        builder: (_) => const RecommendationsPage(
                          recentQueries: ['fixture'],
                        ),
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(charts.calls, 0);
      expect(personalCalls, 0);
      await tester.tap(find.text('Generate suggestions'));
      await tester.pumpAndSettle();
      expect(personalCalls, 1);
      final field = find.byKey(const Key('chart-region'));
      await tester.ensureVisible(field);
      await tester.enterText(field, 'IR');
      final load = find.text('Load chart');
      await tester.ensureVisible(load);
      await tester.tap(load);
      await tester.pumpAndSettle();
      expect(find.textContaining('No chart available'), findsOneWidget);
      await tester.ensureVisible(field);
      await tester.enterText(field, 'TR');
      await tester.ensureVisible(load);
      await tester.tap(load);
      await tester.pumpAndSettle();
      final row = find.widgetWithText(ListTile, 'Chart song');
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row.hitTestable());
      await tester.pumpAndSettle();
      expect(selected, 'Chart song Chart artist');
      expect(charts.calls, 2);
      expect(tester.takeException(), isNull);
    },
  );
}
