import 'package:flutter/material.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/media_extraction/application/engine_update_providers.dart';
import 'package:tunehub_app/features/media_extraction/data/android_engine_updates.dart';
import 'package:tunehub_app/features/media_extraction/presentation/android_engine_settings.dart';
import 'package:tunehub_app/features/media_extraction/presentation/engine_update_ui.dart';
import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';

const baseline = (
  ytDlp: '2026.12.06',
  python: '3.14.10',
  deno: null,
  quickJs: null,
  ejs: '0.9.0',
);

EngineUpdateState state({AndroidEngineStatus? android, DesktopEngineStatus? desktop}) => (
  preferences: (automatic: true, interval: const Duration(hours: 24)),
  check: null,
  checking: false,
  android: android,
  desktop: desktop,
);

RuntimeInventory inventory({String platform = 'android', UpdateStrategy strategy = UpdateStrategy.signedApplication}) => RuntimeInventory(
  platform: platform,
  architecture: 'x64',
  bundled: baseline,
  active: baseline,
  integrity: RuntimeIntegrity.appPackaged,
  strategy: strategy,
);

Widget harness(Widget child, {Locale locale = const Locale('en')}) => MaterialApp(
  locale: locale,
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  home: Scaffold(body: ListView(children: [child])),
);

void main() {
  testWidgets('summary uses native active and pending Android versions in RTL', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final android = AndroidEngineStatus.fromMap({
      'standalone': true, 'enabled': true,
      'activeYtDlp': '2026.12.12', 'pending': '2026.12.15',
      'restartRequired': true,
    });
    await tester.pumpWidget(harness(EngineUpdateSummary(
      state: state(android: android), inventory: inventory(), signedDesktop: false,
    ), locale: const Locale('fa')));
    await tester.pumpAndSettle();
    expect(find.text('yt-dlp 2026.12.12'), findsOneWidget);
    expect(find.text('→ yt-dlp 2026.12.15'), findsOneWidget);
    expect(find.text('yt-dlp 2026.12.06'), findsNothing);
    final l = AppLocalizations.of(tester.element(find.byType(EngineUpdateSummary)))!;
    expect(find.text(l.engineActivationPending), findsOneWidget);
    expect(Directionality.of(tester.element(find.text(l.engineActivationPending))), TextDirection.rtl);
    expect(find.text(l.restartRequired), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reloading native engine takes precedence over pending activation and stale offer', (tester) async {
    await tester.pumpWidget(harness(EngineUpdateSummary(
      state: state(android: AndroidEngineStatus.fromMap({
        'standalone': true, 'enabled': true, 'restartRequired': true,
        'operation': 'reloading', 'pending': '2026.12.15',
        'updateVersion': '2026.12.15', 'activeYtDlp': '2026.12.12',
      })), inventory: inventory(), signedDesktop: false,
    )));
    final l = AppLocalizations.of(tester.element(find.byType(EngineUpdateSummary)))!;
    expect(find.text(l.activatingEngineAfterCurrentExtractionFinishes), findsOneWidget);
    expect(find.text(l.verifiedUpdateAvailable), findsNothing);
    expect(find.text(l.restartRequired), findsNothing);
  });

  testWidgets('store and unconfigured desktop do not promise automatic installs', (tester) async {
    await tester.pumpWidget(harness(EngineUpdateSummary(
      state: state(), inventory: inventory(platform: 'ios'), signedDesktop: false,
    )));
    expect(find.text('Updates through a signed app release'), findsOneWidget);
    expect(find.text('Automatic checks on'), findsOneWidget);
    expect(find.text('Automatic updates on'), findsNothing);
    await tester.pumpWidget(harness(EngineUpdateSummary(
      state: state(), inventory: inventory(platform: 'linux', strategy: UpdateStrategy.reviewedDesktopBundle), signedDesktop: false,
    )));
    expect(find.text('Signed downloads not configured for this build'), findsOneWidget);
  });

  testWidgets('failed native selection is not replaced by packaged inventory', (tester) async {
    await tester.pumpWidget(harness(EngineUpdateSummary(
      state: state(android: AndroidEngineStatus.fromMap({
        'standalone': true, 'enabled': true, 'state': 'rollback_required', 'restartRequired': true,
      })), inventory: inventory(), signedDesktop: false,
    )));
    expect(find.text('Engine recovery required'), findsOneWidget);
    expect(find.text('No active engine reported'), findsOneWidget);
    expect(find.text('yt-dlp 2026.12.06'), findsNothing);
  });

  testWidgets('progress is bounded and missing length is indeterminate', (tester) async {
    await tester.pumpWidget(harness(const EngineTransferProgress(received: 150, total: 100, label: 'Downloading')));
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 1);
    await tester.pumpWidget(harness(const EngineTransferProgress(received: 10, total: null, label: 'Downloading')));
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('pending Android engine cannot install a stale offer', (tester) async {
    final actions = <AndroidEngineAction>[];
    await tester.pumpWidget(harness(AndroidEngineSettings(
      status: AndroidEngineStatus.fromMap({
        'standalone': true, 'enabled': true, 'restartRequired': true,
        'pending': '2026.12.12', 'updateVersion': '2026.12.12',
        'activeYtDlp': '2026.12.06', 'canRestore': true,
      }), perform: (action) async => actions.add(action),
    )));
    expect(find.text('Download verified engine'), findsNothing);
    expect(find.text('Engine activation pending'), findsOneWidget);
    expect(find.textContaining('Reload only the extraction engine'), findsOneWidget);
    expect(find.textContaining('fully close'), findsNothing);
    await tester.ensureVisible(find.text('Reload engine'));
    await tester.tap(find.text('Reload engine'));
    await tester.pumpAndSettle();
    expect(actions, [AndroidEngineAction.reload]);
    actions.clear();
    await tester.ensureVisible(find.text('Restore bundled engine'));
    await tester.tap(find.text('Restore bundled engine'));
    await tester.pumpAndSettle();
    expect(actions, isEmpty);
    await tester.tap(find.byKey(const Key('confirm-engine-recovery')));
    await tester.pumpAndSettle();
    expect(actions, [AndroidEngineAction.restore]);
  });
}
