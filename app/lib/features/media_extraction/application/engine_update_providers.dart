import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/features/settings/data/settings_storage.dart';
import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';

import '../data/android_engine_updates.dart';
import '../data/ios_engine_inventory.dart';
import '../data/upstream_engine_release.dart';
import 'engine_update_service.dart';

final _runtimeCatalogProvider = Provider<Future<RuntimeCatalog> Function()>((
  ref,
) {
  Future<RuntimeCatalog>? catalog;
  return () => catalog ??= rootBundle
      .loadString('packages/tunehub_ytdlp/runtime.lock.json')
      .then(RuntimeCatalog.parse);
});

final desktopRuntimeStoreProvider =
    Provider<Future<DesktopRuntimeStore> Function()>((ref) {
      final catalog = ref.watch(_runtimeCatalogProvider);
      DesktopRuntimeStore? store;
      return () async {
        if (store case final existing?) return existing;
        final directory = await getApplicationSupportDirectory();
        final pins = await catalog();
        return store ??= DesktopRuntimeStore(
          directory: Directory(
            '${directory.path}${Platform.pathSeparator}extraction-runtime',
          ),
          catalog: pins,
        );
      };
    });

final engineUpdateServiceProvider = Provider<EngineUpdateService>((ref) {
  final mobile = Platform.isAndroid || Platform.isIOS;
  final target = mobile
      ? Abi.current().toString()
      : BundledRuntime.currentTarget();
  // Abi's platform and architecture are separated by an underscore.
  return EngineUpdateService(
    catalog: ref.watch(_runtimeCatalogProvider),
    target: target.replaceFirst('_', '-'),
    readLatest: UpstreamEngineRelease().latest,
    desktop: mobile ? null : ref.watch(desktopRuntimeStoreProvider),
    readIosEngine: Platform.isIOS ? const IosEngineInventory().read : null,
  );
});

final engineInventoryProvider = FutureProvider<RuntimeInventory>((ref) {
  return ref.watch(engineUpdateServiceProvider).inventory();
});

final approvedEngineUpdateProvider = FutureProvider<ApprovedRuntime?>((
  ref,
) async {
  final service = ref.watch(engineUpdateServiceProvider);
  final inventory = await ref.watch(engineInventoryProvider.future);
  return service.approvedUpdate(inventory);
});

final engineCompatibilityProvider = FutureProvider<UpdateCompatibility>((
  ref,
) async {
  final latest = ref.watch(engineUpdatesProvider).value?.check?.latest;
  final service = ref.watch(engineUpdateServiceProvider);
  final inventory = await ref.watch(engineInventoryProvider.future);
  return service.compatibility(inventory, latest);
});

final androidEngineUpdatesProvider = Provider<AndroidEngineUpdates?>((ref) {
  return Platform.isAndroid ? const AndroidEngineUpdates() : null;
});

final desktopRuntimeDownloaderProvider =
    Provider<Future<DesktopRuntimeDownloader> Function()?>((ref) {
      if ((!Platform.isMacOS && !Platform.isLinux && !Platform.isWindows) ||
          !DesktopRuntimeTrust.fromBuild().canVerify) {
        return null;
      }
      final store = ref.watch(desktopRuntimeStoreProvider);
      DesktopRuntimeDownloader? downloader;
      Future<DesktopRuntimeDownloader>? opening;
      ref.onDispose(() {
        if (downloader case final opened?) unawaited(opened.close());
      });
      return () {
        if (downloader case final opened?) return Future.value(opened);
        return opening ??= () async {
          try {
            final opened = DesktopRuntimeDownloader(await store());
            if (!ref.mounted) {
              await opened.close();
              throw const RuntimeException('runtime_download_cancelled');
            }
            return downloader = opened;
          } finally {
            opening = null;
          }
        }();
      };
    });

enum DesktopEngineStep {
  checking,
  current,
  available,
  downloading,
  verifying,
  installing,
  deferred,
  installed,
  failed,
}

typedef DesktopEngineStatus = ({
  DesktopEngineStep step,
  SignedDesktopRuntimeApproval? offer,
  int bytes,
  String? error,
});

typedef EngineUpdateState = ({
  EngineUpdatePreferences preferences,
  EngineReleaseCheck? check,
  bool checking,
  AndroidEngineStatus? android,
  DesktopEngineStatus? desktop,
});

final engineUpdatesProvider =
    AsyncNotifierProvider<EngineUpdatesController, EngineUpdateState>(
      EngineUpdatesController.new,
    );

class EngineUpdatesController extends AsyncNotifier<EngineUpdateState> {
  Timer? _timer;
  bool _checking = false;
  bool _androidWorking = false;
  bool _desktopWorking = false;
  Timer? _androidPoll;
  late SettingsStorage _storage;

  @override
  Future<EngineUpdateState> build() async {
    _storage = SettingsStorage(ref.watch(discoveryProvider).repository);
    ref.onDispose(() {
      _timer?.cancel();
      _androidPoll?.cancel();
    });
    final android = ref.watch(androidEngineUpdatesProvider);
    final preferences = await _storage.readEngineUpdates();
    final snapshot = await android?.status();
    if (ref.mounted && preferences.automatic) _schedule(Duration.zero);
    if (ref.mounted && snapshot?.state == 'trial_activation') _pollAndroid();
    return (
      preferences: preferences,
      check: null,
      checking: false,
      android: snapshot,
      desktop: null,
    );
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(_check(manual: false)));
  }

  Future<void> setPreferences(EngineUpdatePreferences preferences) async {
    final current = state.value;
    if (current == null) return;
    await _storage.writeEngineUpdates(preferences);
    if (!ref.mounted) return;
    final latest = state.value ?? current;
    state = AsyncData((
      preferences: preferences,
      check: latest.check,
      checking: latest.checking,
      android: latest.android,
      desktop: latest.desktop,
    ));
    _timer?.cancel();
    if (preferences.automatic) _schedule(Duration.zero);
  }

  Future<void> checkNow() async {
    await Future.wait([_check(manual: true), _checkDesktop()]);
  }

  void _updateDesktop(
    DesktopEngineStep? step, {
    SignedDesktopRuntimeApproval? offer,
    int bytes = 0,
    String? error,
  }) {
    if (!ref.mounted || state.value == null) return;
    final latest = state.value!;
    state = AsyncData((
      preferences: latest.preferences,
      check: latest.check,
      checking: latest.checking,
      android: latest.android,
      desktop: step == null
          ? null
          : (step: step, offer: offer, bytes: bytes, error: error),
    ));
  }

  Future<void> _checkDesktop() async {
    final load = ref.read(desktopRuntimeDownloaderProvider);
    if (load == null ||
        _desktopWorking ||
        state.value == null ||
        state.value?.desktop?.step == DesktopEngineStep.deferred) {
      return;
    }
    _desktopWorking = true;
    _updateDesktop(DesktopEngineStep.checking);
    try {
      final offer = await (await load()).check();
      _updateDesktop(
        offer == null ? DesktopEngineStep.current : DesktopEngineStep.available,
        offer: offer,
      );
    } on RuntimeException catch (failure) {
      _updateDesktop(DesktopEngineStep.failed, error: failure.code);
    } on Exception {
      _updateDesktop(
        DesktopEngineStep.failed,
        error: 'runtime_download_failed',
      );
    } finally {
      _desktopWorking = false;
    }
  }

  Future<void> installDesktopUpdate() async {
    final load = ref.read(desktopRuntimeDownloaderProvider);
    final status = state.value?.desktop;
    final offer = status?.offer;
    if (load == null ||
        _desktopWorking ||
        offer == null ||
        (status?.step != DesktopEngineStep.available &&
            status?.step != DesktopEngineStep.deferred)) {
      return;
    }
    _desktopWorking = true;
    final deferred = status!.step == DesktopEngineStep.deferred;
    _updateDesktop(
      deferred ? DesktopEngineStep.installing : DesktopEngineStep.downloading,
      offer: offer,
      bytes: deferred ? status.bytes : 0,
    );
    try {
      final downloader = await load();
      if (!ref.mounted) return;
      final installed = await downloader.install(
        offer,
        progress: (progress) {
          final step = switch (progress.phase) {
            DesktopDownloadPhase.downloading => DesktopEngineStep.downloading,
            DesktopDownloadPhase.verifying => DesktopEngineStep.verifying,
            DesktopDownloadPhase.installing => DesktopEngineStep.installing,
            DesktopDownloadPhase.deferred => DesktopEngineStep.deferred,
          };
          if (!ref.mounted) return;
          final previous = state.value?.desktop;
          if (step == DesktopEngineStep.downloading &&
              previous?.step == step &&
              progress.bytes - previous!.bytes < 256 * 1024) {
            return;
          }
          _updateDesktop(step, offer: offer, bytes: progress.bytes);
        },
      );
      if (installed && ref.mounted) {
        ref.invalidate(engineInventoryProvider);
        _updateDesktop(DesktopEngineStep.installed, offer: offer);
      }
    } on RuntimeException catch (failure) {
      if (failure.code == 'runtime_download_cancelled' ||
          failure.code == 'runtime_busy') {
        _updateDesktop(
          DesktopEngineStep.available,
          offer: offer,
          error: failure.code,
        );
      } else {
        _updateDesktop(DesktopEngineStep.failed, error: failure.code);
      }
    } on Exception {
      _updateDesktop(
        DesktopEngineStep.failed,
        error: 'runtime_download_failed',
      );
    } finally {
      _desktopWorking = false;
    }
  }

  Future<void> cancelDesktopUpdate() async {
    final load = ref.read(desktopRuntimeDownloaderProvider);
    final status = state.value?.desktop;
    if (load == null || status == null) return;
    await (await load()).cancel();
    if (status.step == DesktopEngineStep.deferred) {
      _updateDesktop(
        DesktopEngineStep.available,
        offer: status.offer,
        error: 'runtime_download_cancelled',
      );
    }
  }

  Future<void> _check({required bool manual}) async {
    final current = state.value;
    if (_checking ||
        current == null ||
        (!manual && !current.preferences.automatic)) {
      return;
    }
    if (current.android?.enabled == true) {
      await performAndroid(AndroidEngineAction.check);
      if (ref.mounted && state.value?.preferences.automatic == true) {
        _schedule(state.value!.preferences.interval);
      }
      return;
    }
    _checking = true;
    final service = ref.read(engineUpdateServiceProvider);
    state = AsyncData((
      preferences: current.preferences,
      check: current.check,
      checking: true,
      android: current.android,
      desktop: current.desktop,
    ));
    try {
      final result = await service.check(
        manual: manual,
        automatic: current.preferences.automatic,
        interval: current.preferences.interval,
      );
      if (!ref.mounted) return;
      final latest = state.value ?? current;
      final preferences = latest.preferences;
      state = AsyncData((
        preferences: preferences,
        check: result,
        checking: false,
        android: latest.android,
        desktop: latest.desktop,
      ));
      if (preferences.automatic) _schedule(preferences.interval);
    } finally {
      _checking = false;
    }
  }

  void _updateAndroid(AndroidEngineStatus value) {
    if (!ref.mounted || state.value == null) return;
    final current = state.value!;
    state = AsyncData((
      preferences: current.preferences,
      check: current.check,
      checking: current.checking,
      android: value,
      desktop: current.desktop,
    ));
  }

  void _pollAndroid() {
    _androidPoll?.cancel();
    _androidPoll = Timer.periodic(const Duration(milliseconds: 350), (
      timer,
    ) async {
      final current = state.value?.android;
      if (!_androidWorking &&
          current?.state != 'trial_activation' &&
          current?.operation == null) {
        timer.cancel();
        return;
      }
      try {
        final snapshot = await ref.read(androidEngineUpdatesProvider)?.status();
        if (snapshot != null && timer.isActive) _updateAndroid(snapshot);
      } on PlatformException {
        timer.cancel();
      }
    });
  }

  Future<void> performAndroid(AndroidEngineAction action) async {
    final android = ref.read(androidEngineUpdatesProvider);
    if (android == null) return;
    if (action == AndroidEngineAction.cancel) {
      _updateAndroid(await android.perform(action));
      return;
    }
    if (_androidWorking) return;
    _androidWorking = true;
    _pollAndroid();
    try {
      final result = await android.perform(action);
      _androidPoll?.cancel();
      _updateAndroid(result);
    } on PlatformException {
      _androidPoll?.cancel();
      if (ref.mounted) _updateAndroid(await android.status());
    } finally {
      _androidWorking = false;
    }
  }

  Future<void> install(String sourcePath, ApprovedRuntime approval) async {
    final source = Directory(sourcePath);
    if (!source.isAbsolute) {
      throw const RuntimeException('runtime_source_invalid');
    }
    await ref
        .read(engineUpdateServiceProvider)
        .install(source, approval.manifestDigest);
    if (ref.mounted) ref.invalidate(engineInventoryProvider);
  }

  Future<void> rollback() async {
    await ref.read(engineUpdateServiceProvider).rollback();
    if (ref.mounted) {
      ref.invalidate(engineInventoryProvider);
      if (state.value?.desktop?.step == DesktopEngineStep.installed) {
        _updateDesktop(null);
      }
    }
  }
}
