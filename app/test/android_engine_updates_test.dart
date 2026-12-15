import 'package:flutter/material.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/media_extraction/data/android_engine_updates.dart';
import 'package:tunehub_app/features/media_extraction/presentation/android_engine_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Android bridge projects verified offers and dispatches fixed actions',
    () async {
      const bridge = AndroidEngineUpdates();
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(bridge.channel, (call) async {
        calls.add(call.method);
        return <String, Object?>{
          'standalone': true,
          'enabled': true,
          'verifiedModular': true,
          'activeYtDlp': '2026.12.06',
          'activeEjs': '0.9.0',
          'updateVersion': '2026.12.12',
          'downloadBytes': 3017640,
          'receivedBytes': 1508820,
          'restartRequired': true,
          'previous': '2026.12.06',
        };
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(bridge.channel, null),
      );
      final state = await bridge.status();
      expect(state.enabled, isTrue);
      expect(state.update, '2026.12.12');
      expect(state.progress, 0.5);
      expect(state.requiresRestart, isTrue);
      await bridge.perform(AndroidEngineAction.install);
      await bridge.perform(AndroidEngineAction.cancel);
      await bridge.perform(AndroidEngineAction.rollback);
      await bridge.perform(AndroidEngineAction.restore);
      await bridge.perform(AndroidEngineAction.reload);
      expect(calls, ['status', 'install', 'cancel', 'rollback', 'restore', 'reload']);
    },
  );

  testWidgets(
    'Persian settings show pending activation and allow verified rollback',
    (tester) async {
      final actions = <AndroidEngineAction>[];
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: AndroidEngineSettings(
              status: AndroidEngineStatus.fromMap({
                'enabled': true,
                'verifiedModular': true,
                'restartRequired': true,
                'activeYtDlp': '2026.12.06',
                'activeEjs': '0.9.0',
                'pending': '2026.12.12',
                'previous': '2026.12.06',
                'canRestore': true,
              }),
              perform: (action) async => actions.add(action),
            ),
          ),
        ),
      );
      final restart = find.text(
        'فعال‌سازی موتور در انتظار است',
      );
      expect(restart, findsOneWidget);
      expect(Directionality.of(tester.element(restart)), TextDirection.rtl);
      await tester.tap(find.text('بازگردانی موتور تأییدشدهٔ قبلی'));
      await tester.pumpAndSettle();
      expect(actions, isEmpty);
      await tester.tap(find.byKey(const Key('confirm-engine-recovery')));
      await tester.pumpAndSettle();
      expect(actions, [AndroidEngineAction.rollback]);
    },
  );

  testWidgets('an ineligible distribution shows its signed-app update policy', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        supportedLocales: AppLocalizations.supportedLocales, localizationsDelegates: AppLocalizations.localizationsDelegates, home: Scaffold(
          body: AndroidEngineSettings(
            status: AndroidEngineStatus.fromMap({
              'standalone': true,
              'enabled': false,
            }),
            perform: (_) async => fail('No update should be started'),
          ),
        ),
      ),
    );
    expect(
      find.text('This build or Android version uses signed app updates'),
      findsOneWidget,
    );
    expect(find.text('Download verified engine'), findsNothing);
  });
}
