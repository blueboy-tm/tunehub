import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/media_extraction/application/engine_update_providers.dart';
import 'package:tunehub_app/features/media_extraction/application/engine_update_service.dart';
import 'package:tunehub_app/features/media_extraction/data/android_engine_updates.dart';
import 'package:tunehub_app/features/settings/data/settings_storage.dart';
import 'package:tunehub_core/tunehub_core.dart';

class _Android extends AndroidEngineUpdates {
  final calls = <AndroidEngineAction>[];
  bool enabled = true;
  bool pending = false;
  bool offered = false;
  bool hasOffer = true;
  int failures = 0;
  String failureCode = 'network_timeout';
  String? failure;
  Completer<void>? installGate;
  bool cancelled = false;

  @override
  Future<AndroidEngineStatus> status() async => AndroidEngineStatus.fromMap({
    'enabled': enabled,
    'standalone': enabled,
    'state': pending ? 'pending_restart' : 'bundled',
    'restartRequired': pending,
    'pending': pending ? '2026.12.12' : null,
    'updateVersion': offered ? '2026.12.12' : null,
    'activeYtDlp': '2026.12.06',
    'updateFailure': failure,
  });

  @override
  Future<AndroidEngineStatus> perform(AndroidEngineAction action) async {
    calls.add(action);
    switch (action) {
      case AndroidEngineAction.check:
        failure = null;
        if (failures > 0) {
          failures--;
          failure = failureCode;
          throw PlatformException(code: failureCode);
        }
        offered = hasOffer;
        break;
      case AndroidEngineAction.install:
        await installGate?.future;
        if (cancelled) {
          failure = 'cancelled';
          throw PlatformException(code: failure!);
        }
        offered = false;
        pending = true;
        break;
      case AndroidEngineAction.cancel:
        cancelled = true;
        if (installGate case final gate?) {
          if (!gate.isCompleted) gate.complete();
        }
        break;
      case AndroidEngineAction.rollback:
      case AndroidEngineAction.restore:
        pending = true;
        offered = false;
        break;
    }
    return status();
  }
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 200; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Timed out waiting for automatic update state');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<ProviderContainer> settings(
    _Android android, {
    bool? automatic,
    List<Duration> delays = const [Duration.zero, Duration.zero],
  }) async {
    final repository = LocalRepository(MemoryIdentityCacheStore());
    if (automatic != null) {
      await SettingsStorage(repository).writeEngineUpdates((
        automatic: automatic,
        interval: const Duration(hours: 72),
      ));
    }
    final discovery = Discovery(repository, MemoryIdentityCacheStore(), []);
    final scope = ProviderContainer(
      overrides: [
        discoveryProvider.overrideWithValue(discovery),
        androidEngineUpdatesProvider.overrideWithValue(android),
        desktopRuntimeDownloaderProvider.overrideWithValue(null),
        androidUpdateRetryDelaysProvider.overrideWithValue(delays),
        engineUpdateServiceProvider.overrideWithValue(
          EngineUpdateService(
            catalog: () async => throw StateError('Unexpected catalog read'),
            target: 'android-x64',
            readLatest: () async => '2026.12.12',
          ),
        ),
      ],
    );
    addTearDown(() {
      scope.dispose();
      discovery.dispose();
    });
    await scope.read(engineUpdatesProvider.future);
    return scope;
  }

  test('eligible new install automatically stages a signed offer', () async {
    final android = _Android();
    final scope = await settings(android);
    expect(
      scope.read(engineUpdatesProvider).requireValue.preferences.automatic,
      isTrue,
    );
    await _until(
      () =>
          scope
              .read(engineUpdatesProvider)
              .requireValue
              .android
              ?.requiresRestart ==
          true,
    );
    expect(android.calls, [
      AndroidEngineAction.check,
      AndroidEngineAction.install,
    ]);
    expect(
      scope.read(engineUpdatesProvider).requireValue.android?.ytDlp,
      '2026.12.06',
    );
  });

  test('saved opt-out and manual check remain manual', () async {
    final android = _Android();
    final scope = await settings(android, automatic: false);
    final preferences = scope
        .read(engineUpdatesProvider)
        .requireValue
        .preferences;
    expect(preferences.automatic, isFalse);
    expect(preferences.interval, const Duration(hours: 72));
    expect(android.calls, isEmpty);
    await scope.read(engineUpdatesProvider.notifier).checkNow();
    expect(android.calls, [AndroidEngineAction.check]);
    expect(android.pending, isFalse);
  });

  test(
    'ineligible and already staged installations do not auto-install',
    () async {
      final disabled = _Android()..enabled = false;
      final pending = _Android()..pending = true;
      final a = await settings(disabled);
      await settings(pending);
      expect(
        a.read(engineUpdatesProvider).requireValue.preferences.automatic,
        isFalse,
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(disabled.calls, isEmpty);
      expect(pending.calls, isEmpty);
    },
  );

  test(
    'transient errors retry within budget; permanent failures stop',
    () async {
      final transient = _Android()..failures = 5;
      await settings(transient);
      await _until(() => transient.calls.length == 3);
      final permanent = _Android()
        ..failures = 5
        ..failureCode = 'signature_invalid';
      await settings(permanent);
      await _until(() => permanent.calls.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(transient.calls, List.filled(3, AndroidEngineAction.check));
      expect(permanent.calls, [AndroidEngineAction.check]);
      expect(transient.pending || permanent.pending, isFalse);
    },
  );

  test('no offer causes no install', () async {
    final android = _Android()..hasOffer = false;
    await settings(android);
    await _until(() => android.calls.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(android.calls, [AndroidEngineAction.check]);
  });

  test('opt-out interrupts automatic retry delay', () async {
    final android = _Android()..failures = 3;
    final scope = await settings(
      android,
      delays: [const Duration(milliseconds: 150)],
    );
    await _until(() => android.calls.isNotEmpty);
    await scope.read(engineUpdatesProvider.notifier).setPreferences((
      automatic: false,
      interval: const Duration(hours: 24),
    ));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(
      android.calls.where((a) => a == AndroidEngineAction.check).length,
      1,
    );
    expect(android.pending, isFalse);
  });

  test('manual restore interrupts an in-flight automatic install', () async {
    final android = _Android()..installGate = Completer<void>();
    final scope = await settings(android);
    await _until(() => android.calls.contains(AndroidEngineAction.install));
    await scope
        .read(engineUpdatesProvider.notifier)
        .performAndroid(AndroidEngineAction.restore);
    expect(android.calls, [
      AndroidEngineAction.check,
      AndroidEngineAction.install,
      AndroidEngineAction.cancel,
      AndroidEngineAction.restore,
    ]);
    expect(android.cancelled, isTrue);
  });
}
