import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/media_extraction/application/engine_update_providers.dart';
import 'package:tunehub_app/features/media_extraction/application/engine_update_service.dart';
import 'package:tunehub_app/features/media_extraction/data/ios_engine_inventory.dart';
import 'package:tunehub_app/features/media_extraction/data/upstream_engine_release.dart';
import 'package:tunehub_app/features/media_extraction/presentation/engine_settings.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';

const _emptyDigest =
    'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

Matcher _failure(String code) => throwsA(
  isA<RuntimeException>().having((failure) => failure.code, 'code', code),
);

Map<String, Object> _catalog(
  String target, [
  List<Object> approved = const [],
]) => {
  'schema': 1,
  'yt_dlp_version': '2026.01.01',
  'deno_version': '2.0.0',
  'ejs_version': '0.8.0',
  'mobile': {
    'python_version': '3.14.0',
    'ios_jsc_adapter_version': '1.0.0',
    'android_javet_version': '6.0.2',
  },
  'targets': {target: {}},
  'desktop_updates': approved,
};

Future<({Directory directory, Map<String, String> approval, String executable})>
_fixture(Directory root, String target, String version) async {
  final directory = await Directory('${root.path}/source-$version').create();
  final yt = Platform.isWindows
      ? 'yt-dlp/yt-dlp.exe'
      : Platform.isMacOS
      ? 'yt-dlp/yt-dlp_macos'
      : 'yt-dlp';
  final deno = Platform.isWindows
      ? 'deno.exe'
      : Platform.isMacOS
      ? (target == 'macos-arm64' ? 'deno-arm64' : 'deno-x64')
      : 'deno';
  for (final name in [yt, deno]) {
    final file = await File('${directory.path}/$name').create(recursive: true);
    if (!Platform.isWindows) {
      expect((await Process.run('/bin/chmod', ['755', file.path])).exitCode, 0);
    }
  }
  final versions = {
    'yt_dlp_version': version,
    'deno_version': '2.0.0',
    'ejs_version': '0.8.0',
  };
  await File('${directory.path}/manifest.json').writeAsString(
    jsonEncode({
      'schema': Platform.isWindows || Platform.isMacOS ? 2 : 1,
      'target': target,
      if (Platform.isWindows || Platform.isMacOS) 'yt_dlp_executable': yt,
      ...versions,
      'files': {yt: _emptyDigest, deno: _emptyDigest},
    }),
  );
  final verified = await BundledRuntime.load(directory: directory);
  return (
    directory: directory,
    executable: yt,
    approval: {
      'target': target,
      'manifest_sha256': verified.manifestDigest,
      ...versions,
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the production runtime catalog is bundled as a Flutter asset',
    () async {
      final catalog = RuntimeCatalog.parse(
        await rootBundle.loadString('packages/tunehub_ytdlp/runtime.lock.json'),
      );
      expect(catalog.desktop.deno, isNotNull);
      expect(catalog.mobile.python, isNotNull);
      expect(catalog.mobile.ytDlp, catalog.desktop.ytDlp);
    },
  );

  testWidgets('engine settings shows localized mobile availability and RTL', (
    tester,
  ) async {
    final discovery = Discovery(
      LocalRepository(MemoryIdentityCacheStore()),
      MemoryIdentityCacheStore(),
      [],
    );
    addTearDown(discovery.dispose);
    var checks = 0;
    final catalog = RuntimeCatalog.parse(jsonEncode(_catalog('linux-x64')));
    final service = EngineUpdateService(
      catalog: () async => catalog,
      target: 'android-arm64',
      readLatest: () async {
        checks++;
        return '2026.02.01';
      },
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          discoveryProvider.overrideWithValue(discovery),
          engineUpdateServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(
          locale: Locale('fa'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(body: EngineSettings()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final action = find.text('بررسی به‌روزرسانی موتور');
    expect(action, findsOneWidget);
    expect(Directionality.of(tester.element(action)), TextDirection.rtl);
    expect(checks, 0);
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(checks, 1);
    expect(
      find.textContaining(
        'نسخهٔ جدید موتور به به‌روزرسانی امضاشدهٔ برنامه نیاز دارد',
      ),
      findsOneWidget,
    );
  });

  test('rejects invalid pins and approvals for unsupported targets', () {
    expect(
      () => RuntimeCatalog.parse('{'),
      _failure('runtime_catalog_invalid'),
    );
    final data = _catalog('linux-x64', [
      {
        'target': 'unrecognized',
        'manifest_sha256': _emptyDigest,
        'yt_dlp_version': '2026.02.01',
        'deno_version': '2.0.0',
        'ejs_version': '0.8.0',
      },
    ]);
    expect(
      () => RuntimeCatalog.parse(jsonEncode(data)),
      _failure('runtime_catalog_invalid'),
    );
  });

  test('only consumes stable release tags and rejects oversized metadata', () {
    expect(
      UpstreamEngineRelease.parse(
        '{"draft":false,"prerelease":false,"tag_name":"2026.10.01","assets":[{"url":"https://example.test"}]}',
      ),
      '2026.10.01',
    );
    for (final body in [
      '{"draft":false,"prerelease":true,"tag_name":"2026.10.01"}',
      '{"draft":true,"prerelease":false,"tag_name":"2026.10.01"}',
      '{"draft":false,"prerelease":false,"tag_name":"unexpected"}',
      ' ' * (UpstreamEngineRelease.maxBytes + 1),
    ]) {
      expect(() => UpstreamEngineRelease.parse(body), throwsFormatException);
    }
    expect(compareRuntimeVersions('2026.10.01', '2026.2.05'), greaterThan(0));
    expect(
      compareRuntimeVersions('2026.10.01.1', '2026.10.01'),
      greaterThan(0),
    );
  });

  test(
    'coalesces checks, respects opt-in and interval, caches sanitized result',
    () async {
      var now = DateTime.utc(2026, 1, 1);
      var calls = 0;
      final release = Completer<String>();
      final pins = RuntimeCatalog.parse(jsonEncode(_catalog('linux-x64')));
      final service = EngineUpdateService(
        catalog: () async => pins,
        target: 'android-arm64',
        readLatest: () {
          calls++;
          if (calls == 1) return release.future;
          throw const SocketException('https://example.test/private');
        },
        clock: () => now,
      );
      const interval = Duration(hours: 12);
      expect(
        await service.check(
          manual: false,
          automatic: false,
          interval: interval,
        ),
        isNull,
      );
      expect(calls, 0);
      final first = service.check(
        manual: true,
        automatic: false,
        interval: interval,
      );
      final second = service.check(
        manual: false,
        automatic: true,
        interval: interval,
      );
      expect(calls, 1);
      release.complete('2026.02.01');
      final result = await first;
      expect(await second, result);
      now = now.add(const Duration(hours: 11));
      expect(
        await service.check(manual: false, automatic: true, interval: interval),
        result,
      );
      expect(calls, 1);
      now = now.add(const Duration(hours: 1));
      final failed = await service.check(
        manual: false,
        automatic: true,
        interval: interval,
      );
      expect(failed, (
        checkedAt: now,
        latest: '2026.02.01',
        error: 'update_check_failed',
      ));
      expect(
        await service.check(manual: true, automatic: false, interval: interval),
        failed,
      );
      expect(calls, 2);
    },
  );

  for (final target in ['android-arm64', 'ios-arm64']) {
    test(
      '$target reports upstream updates and rejects in-place operations',
      () async {
        final pins = RuntimeCatalog.parse(jsonEncode(_catalog('linux-x64')));
        final service = EngineUpdateService(
          catalog: () async => pins,
          target: target,
          readLatest: () async => '2026.02.01',
          readIosEngine: target.startsWith('ios')
              ? () async => (versions: pins.mobile, applicationBuild: '1.0 (2)', jscAdapterVersion: pins.iosJscAdapterVersion)
              : null,
        );
        final inventory = await service.inventory();
        expect(inventory.architecture, 'arm64');
        final expected = target.startsWith('ios-') ? pins.mobile : pins.android;
        expect(inventory.active, expected);
        expect(inventory.bundled, expected);
        expect(inventory.javetVersion, target.startsWith('ios-') ? null : '6.0.2');
        expect(inventory.integrity, RuntimeIntegrity.appPackaged);
        expect(inventory.strategy, UpdateStrategy.signedApplication);
        expect(
          await service.compatibility(inventory, '2026.02.01'),
          UpdateCompatibility.appUpdateRequired,
        );
        expect(
          await service.compatibility(inventory, '2026.01.01'),
          UpdateCompatibility.current,
        );
        await expectLater(
          service.install(Directory('unused'), _emptyDigest),
          _failure('runtime_requires_app_update'),
        );
        await expectLater(
          service.rollback(),
          _failure('runtime_requires_app_update'),
        );
      },
    );
  }

  test(
    'iOS verifies the native report against all four bundled pins',
    () async {
      const channel = MethodChannel('dev.tunehub/ios_engine_inventory');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final pins = RuntimeCatalog.parse(jsonEncode(_catalog('linux-x64')));
      final report = <String, Object?>{
        'ytDlp': pins.mobile.ytDlp,
        'ejs': pins.mobile.ejs,
        'python': pins.mobile.python,
        'jscAdapter': pins.iosJscAdapterVersion,
        'applicationBuild': '1.0 (42)',
      };
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'status');
        return report;
      });
      final service = EngineUpdateService(
        catalog: () async => pins,
        target: 'ios-arm64',
        readLatest: () async => throw StateError('Inventory must be offline'),
        readIosEngine: const IosEngineInventory().read,
      );
      final verified = await service.inventory();
      expect(verified.active, pins.mobile);
      expect(verified.applicationBuild, '1.0 (42)');
      expect(await service.approvedUpdate(verified), isNull);

      for (final field in ['ytDlp', 'ejs', 'python', 'jscAdapter']) {
        final valid = report[field];
        for (final invalid in ['9.9.9', null, 2]) {
          report[field] = invalid;
          final inventory = await service.inventory();
          expect(inventory.bundled, pins.mobile, reason: field);
          expect(inventory.active, isNull, reason: field);
          expect(
            inventory.integrity,
            RuntimeIntegrity.unavailable,
            reason: field,
          );
          expect(inventory.applicationBuild, '1.0 (42)');
        }
        report[field] = valid;
      }
      messenger.setMockMethodCallHandler(channel, null);
      expect((await service.inventory()).active, isNull);
    },
  );

  testWidgets('iOS Settings shows the app build and signed update policy', (
    tester,
  ) async {
    final discovery = Discovery(
      LocalRepository(MemoryIdentityCacheStore()),
      MemoryIdentityCacheStore(),
      [],
    );
    addTearDown(discovery.dispose);
    final pins = RuntimeCatalog.parse(jsonEncode(_catalog('linux-x64')));
    final service = EngineUpdateService(
      catalog: () async => pins,
      target: 'ios-arm64',
      readLatest: () async => '2026.02.01',
      readIosEngine: () async => (
        versions: pins.mobile,
        applicationBuild: '1.0 (42)',
        jscAdapterVersion: pins.iosJscAdapterVersion,
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          discoveryProvider.overrideWithValue(discovery),
          engineUpdateServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(supportedLocales: AppLocalizations.supportedLocales, localizationsDelegates: AppLocalizations.localizationsDelegates, home: Scaffold(body: EngineSettings())),
      ),
    );
    await tester.pumpAndSettle();
    final inventory = find.byKey(const PageStorageKey('engine-runtime-inventory'));
    expect(find.text('App build 1.0 (42)'), findsNothing);
    await tester.tap(inventory);
    await tester.pumpAndSettle();
    expect(find.text('App build 1.0 (42)'), findsOneWidget);
    expect(find.text('Bundled runtime'), findsOneWidget);
    expect(find.text('Active runtime'), findsOneWidget);
    await tester.tap(find.text('Check for engine updates'));
    await tester.pumpAndSettle();
    expect(find.textContaining('requires a signed app update'), findsOneWidget);
    expect(find.text('Install approved runtime'), findsNothing);
    expect(find.text('Roll back runtime'), findsNothing);
  });

  group('desktop runtime store', () {
    final target = BundledRuntime.currentTarget();
    late Directory root;
    late Directory managed;
    late Directory first;
    late Directory second;
    late Directory bundled;
    late Map<String, String> firstApproval;
    late Map<String, String> secondApproval;
    late String firstDigest;
    late String secondDigest;
    late String executable;

    DesktopRuntimeStore store({Map<String, String>? overrideFirst}) {
      return DesktopRuntimeStore(
        directory: managed,
        catalog: RuntimeCatalog.parse(
          jsonEncode(
            _catalog(target, [overrideFirst ?? firstApproval, secondApproval]),
          ),
        ),
        loadBundled: () => BundledRuntime.load(directory: bundled),
      );
    }

    setUp(() async {
      root = await Directory.systemTemp.createTemp('tunehub-engine-');
      managed = Directory('${root.path}/managed');
      bundled = (await _fixture(root, target, '2026.01.01')).directory;
      final candidate = await _fixture(root, target, '2026.02.01');
      first = candidate.directory;
      firstApproval = candidate.approval;
      firstDigest = firstApproval['manifest_sha256']!;
      executable = candidate.executable;
      final successor = await _fixture(root, target, '2026.03.01');
      second = successor.directory;
      secondApproval = successor.approval;
      secondDigest = secondApproval['manifest_sha256']!;
    });

    tearDown(() => root.delete(recursive: true));

    test('an app-only update policy keeps desktop inventory and rollback', () async {
      final engine = store();
      await engine.install(first, firstDigest);
      final service = EngineUpdateService(
        catalog: () async => engine.catalog,
        target: target,
        readLatest: () async => '2026.03.01',
        desktop: () async => engine,
        desktopInstallSupported: false,
      );
      final inventory = await service.inventory();
      expect(inventory.strategy, UpdateStrategy.signedApplication);
      expect(inventory.integrity, RuntimeIntegrity.verified);
      expect(inventory.active?.ytDlp, '2026.02.01');
      expect(inventory.bundled.ytDlp, '2026.01.01');
      expect(await service.approvedUpdate(inventory), isNull);
      expect(await service.compatibility(inventory, '2026.03.01'),
          UpdateCompatibility.appUpdateRequired);
      await expectLater(service.install(second, secondDigest),
          _failure('runtime_requires_app_update'));
      await service.rollback();
      expect((await service.inventory()).active?.ytDlp, '2026.01.01');
    });

    test(
      'rejects an untrusted manifest and a modified payload without activation',
      () async {
        final engine = store();
        await expectLater(
          engine.install(first, _emptyDigest),
          _failure('runtime_manifest_untrusted'),
        );
        await File(
          '${first.path}/$executable',
        ).writeAsString('different bytes');
        await expectLater(
          engine.install(first, firstDigest),
          _failure('runtime_integrity_failed'),
        );
        expect((await engine.inspect()).runtime.ytDlpVersion, '2026.01.01');
        await File('${first.path}/manifest.json').writeAsString('{}');
        await expectLater(
          engine.install(first, firstDigest),
          _failure('runtime_manifest_untrusted'),
        );
      },
    );

    test(
      'rejects a reviewed digest paired with incompatible component metadata',
      () async {
        final engine = store(
          overrideFirst: {...firstApproval, 'deno_version': '2.1.0'},
        );
        await expectLater(
          engine.install(first, firstDigest),
          _failure('runtime_incompatible'),
        );
      },
    );

    test(
      'the app bundle remains available when managed storage is inaccessible',
      () async {
        await File(managed.path).writeAsString('occupied path');
        final fallback = await store().inspect();
        expect(fallback.recovered, isTrue);
        expect(fallback.runtime.ytDlpVersion, '2026.01.01');
        await expectLater(
          store().install(first, firstDigest),
          _failure('runtime_io_failed'),
        );
      },
    );

    test(
      'publishes complete runtimes, preserves previous version and rolls back',
      () async {
        expect((await store().inspect()).runtime.ytDlpVersion, '2026.01.01');
        await store().install(first, firstDigest);
        final firstInstalled = (await store().inspect()).runtime;
        expect(firstInstalled.directory, isNot(first.path));
        expect(firstInstalled.ytDlpVersion, '2026.02.01');
        await store().install(second, secondDigest);
        expect((await store().inspect()).runtime.ytDlpVersion, '2026.03.01');
        expect(await File(firstInstalled.executable).exists(), isTrue);
        await expectLater(
          store().install(first, firstDigest),
          _failure('runtime_incompatible'),
        );
        await store().rollback();
        expect((await store().inspect()).runtime.ytDlpVersion, '2026.02.01');
        await store().rollback();
        expect((await store().inspect()).runtime.ytDlpVersion, '2026.01.01');
      },
    );

    test(
      'recovers from interrupted staging, preserves unrelated directories',
      () async {
        await store().install(first, firstDigest);
        final partial = await Directory(
          '${managed.path}/.stage-interrupted',
        ).create();
        await File('${partial.path}/activation.json').writeAsString('{}');
        final unrelated = await Directory('${managed.path}/user').create();
        await File(
          '${managed.path}/activation-000000000002.json',
        ).writeAsString('{');
        final recovered = await store().inspect();
        expect(recovered.recovered, isTrue);
        expect(recovered.runtime.ytDlpVersion, '2026.02.01');
        await store().install(second, secondDigest);
        expect(await partial.exists(), isFalse);
        expect(await unrelated.exists(), isTrue);
        expect((await store().inspect()).runtime.ytDlpVersion, '2026.03.01');
      },
    );

    test(
      'damaged installed tree falls back to previous verified runtime',
      () async {
        await store().install(first, firstDigest);
        final original = (await store().inspect()).runtime;
        await store().install(second, secondDigest);
        final active = (await store().inspect()).runtime;
        await File(active.executable).writeAsString('changed');
        final recovered = await store().inspect();
        expect(recovered.runtime.directory, original.directory);
        expect(recovered.recovered, isTrue);
        await File(original.executable).writeAsString('also changed');
        expect((await store().inspect()).runtime.ytDlpVersion, '2026.01.01');
      },
    );

    test(
      'rejects install and rollback while an extraction holds the runtime',
      () async {
        final started = Completer<void>();
        final finish = Completer<void>();
        final extraction = store().use((selection) async {
          expect(selection.runtime.ytDlpVersion, '2026.01.01');
          started.complete();
          await finish.future;
        });
        await started.future;
        try {
          await expectLater(
            store().install(first, firstDigest),
            _failure('runtime_busy'),
          );
          await expectLater(store().rollback(), _failure('runtime_busy'));
        } finally {
          finish.complete();
          await extraction;
        }
        await store().install(first, firstDigest);
      },
    );

    test(
      'reports the reviewed target and distinguishes newer unreviewed releases',
      () async {
        final engine = store();
        final service = EngineUpdateService(
          catalog: () async => engine.catalog,
          target: target,
          desktop: () async => engine,
          readLatest: () async => '2026.02.01',
        );
        final inventory = await service.inventory();
        expect(inventory.integrity, RuntimeIntegrity.verified);
        expect(
          await service.compatibility(inventory, '2026.02.01'),
          UpdateCompatibility.approved,
        );
        expect(
          await service.compatibility(inventory, '2026.04.01'),
          UpdateCompatibility.reviewRequired,
        );
        await service.install(first, firstDigest);
        expect((await service.inventory()).active?.ytDlp, '2026.02.01');
      },
    );
  });
}
