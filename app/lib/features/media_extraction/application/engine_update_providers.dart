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

// Warm only the desktop runtime. No extraction or provider request is made.
final desktopRuntimeWarmupProvider = FutureProvider<void>((ref) async {
  if (!Platform.isLinux && !Platform.isWindows && !Platform.isMacOS) return;
  final load = ref.watch(desktopRuntimeStoreProvider);
  await (await load()).prepare();
}, retry: (_, _) => null);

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
    // Both macOS app configurations run in App Sandbox. New engine
    // executables are delivered inside the signed application bundle.
    desktopInstallSupported: !Platform.isMacOS,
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
      if ((!Platform.isLinux && !Platform.isWindows) ||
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
  retrying,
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

final desktopUpdateRetryDelaysProvider = Provider<List<Duration>>(
  (ref) => const [
    Duration(seconds: 5),
    Duration(seconds: 30),
    Duration(minutes: 2),
  ],
);

final androidUpdateRetryDelaysProvider = Provider<List<Duration>>(
  (ref) => ref.watch(desktopUpdateRetryDelaysProvider),
);

class EngineUpdatesController extends AsyncNotifier<EngineUpdateState> {
  Timer? _timer;
  bool _checking = false;
  Future<void>? _androidTask;
  Future<void>? _androidCancellation;
  Completer<void>? _androidInterrupt;
  bool _androidAutomatic = false;
  bool _androidMaintenance = false;
  Future<void>? _desktopTask;
  Future<void>? _desktopCancellation;
  Completer<void>? _desktopInterrupt;
  bool _desktopAutomatic = false;
  bool _rollingBack = false;
  Timer? _androidPoll;
  late SettingsStorage _storage;

  @override
  Future<EngineUpdateState> build() async {
    _storage = SettingsStorage(ref.watch(discoveryProvider).repository);
    final android = ref.watch(androidEngineUpdatesProvider);
    ref.onDispose(() {
      _timer?.cancel();
      _androidPoll?.cancel();
      _interruptDesktop();
      _interruptAndroid();
      if (_androidAutomatic && android != null) {
        unawaited(_cancelNativeAndroid(android, publish: false));
      }
    });
    final snapshot = await android?.status();
    final preferences = await _storage.readEngineUpdates(
      automaticByDefault:
          snapshot?.enabled == true ||
          ref.read(desktopRuntimeDownloaderProvider) != null,
    );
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
    _timer = Timer(
      delay,
      () => unawaited(
        Future.wait<void>([
          _check(manual: false),
          if (state.value?.preferences.automatic == true)
            _automaticDesktopUpdate(),
        ]),
      ),
    );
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
    if (preferences.automatic) {
      _schedule(Duration.zero);
    } else {
      if (_desktopAutomatic) await cancelDesktopUpdate();
      if (_androidAutomatic && ref.mounted) await _stopAndroidWorker();
    }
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

  Future<void> _withDesktopWorker(
    Future<void> Function(DesktopRuntimeDownloader, Completer<void>) run, {
    bool automatic = false,
  }) async {
    final load = ref.read(desktopRuntimeDownloaderProvider);
    if (load == null ||
        _desktopTask != null ||
        _desktopCancellation != null ||
        _rollingBack ||
        state.value == null) {
      return;
    }
    final interrupt = Completer<void>();
    _desktopInterrupt = interrupt;
    _desktopAutomatic = automatic;
    final task = () async {
      try {
        final downloader = await load();
        if (!interrupt.isCompleted) await run(downloader, interrupt);
      } on RuntimeException catch (failure) {
        if (!interrupt.isCompleted) {
          _updateDesktop(DesktopEngineStep.failed, error: failure.code);
        }
      } on Exception {
        if (!interrupt.isCompleted) {
          _updateDesktop(
            DesktopEngineStep.failed,
            error: 'runtime_download_failed',
          );
        }
      }
    }();
    _desktopTask = task;
    try {
      await task;
    } finally {
      _desktopTask = null;
      _desktopInterrupt = null;
      _desktopAutomatic = false;
    }
  }

  Future<void> _checkDesktop() async {
    if (state.value?.desktop?.step == DesktopEngineStep.deferred) return;
    await _withDesktopWorker((downloader, interrupt) async {
      await _readDesktopOffer(downloader, interrupt);
    });
  }

  Future<SignedDesktopRuntimeApproval?> _readDesktopOffer(
    DesktopRuntimeDownloader downloader,
    Completer<void> interrupt,
  ) async {
    _updateDesktop(DesktopEngineStep.checking);
    final offer = await downloader.check();
    if (interrupt.isCompleted) return null;
    _updateDesktop(
      offer == null ? DesktopEngineStep.current : DesktopEngineStep.available,
      offer: offer,
    );
    return offer;
  }

  Future<void> installDesktopUpdate() async {
    final status = state.value?.desktop;
    final offer = status?.offer;
    if (offer == null ||
        (status?.step != DesktopEngineStep.available &&
            status?.step != DesktopEngineStep.deferred)) {
      return;
    }
    await _withDesktopWorker((downloader, interrupt) async {
      try {
        if (status!.step == DesktopEngineStep.available) {
          _updateDesktop(DesktopEngineStep.downloading, offer: offer);
        }
        await _installDesktop(downloader, offer);
      } on RuntimeException catch (failure) {
        if (failure.code != 'runtime_busy') rethrow;
        if (!interrupt.isCompleted) {
          _updateDesktop(
            DesktopEngineStep.available,
            offer: offer,
            error: failure.code,
          );
        }
      }
    });
  }

  Future<bool> _installDesktop(
    DesktopRuntimeDownloader downloader,
    SignedDesktopRuntimeApproval offer,
  ) async {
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
    return installed;
  }

  Future<void> _automaticDesktopUpdate() =>
      _withDesktopWorker((downloader, interrupt) async {
        if (state.value?.preferences.automatic != true) return;
        final delays = ref.read(desktopUpdateRetryDelaysProvider);
        final status = state.value?.desktop;
        var offer = status?.step == DesktopEngineStep.deferred
            ? status?.offer
            : null;
        for (var attempt = 0; !interrupt.isCompleted; attempt++) {
          String failureCode;
          try {
            offer ??= await _readDesktopOffer(downloader, interrupt);
            if (offer == null || interrupt.isCompleted) return;
            if (await _installDesktop(downloader, offer)) return;
            failureCode = 'runtime_busy';
          } on RuntimeException catch (failure) {
            if (interrupt.isCompleted) return;
            failureCode = failure.code;
            if (!const {
              'runtime_busy',
              'runtime_download_busy',
              'runtime_download_failed',
              'runtime_download_timeout',
            }.contains(failureCode)) {
              rethrow;
            }
          }
          if (interrupt.isCompleted) return;
          if (attempt >= delays.length) {
            await downloader.cancel();
            if (!interrupt.isCompleted) {
              _updateDesktop(DesktopEngineStep.failed, error: failureCode);
            }
            return;
          }
          _updateDesktop(
            DesktopEngineStep.retrying,
            offer: offer,
            error: failureCode,
          );
          final ready = Completer<void>();
          final timer = Timer(delays[attempt], ready.complete);
          try {
            await Future.any([ready.future, interrupt.future]);
          } finally {
            timer.cancel();
          }
        }
      }, automatic: true);

  void _interruptDesktop() {
    final interrupt = _desktopInterrupt;
    if (interrupt != null && !interrupt.isCompleted) interrupt.complete();
  }

  Future<void> _stopDesktopWorker() async {
    if (_desktopCancellation case final pending?) return pending;
    final load = ref.read(desktopRuntimeDownloaderProvider);
    if (load == null) return;
    final task = _desktopTask;
    _interruptDesktop();
    final cancellation = () async {
      final downloader = await load();
      await downloader.cancel();
      await task;
      // A commit already underway may have deferred at its lease check.
      await downloader.cancel();
    }();
    _desktopCancellation = cancellation;
    try {
      await cancellation;
    } finally {
      _desktopCancellation = null;
    }
  }

  Future<void> cancelDesktopUpdate() async {
    final status = state.value?.desktop;
    if (status == null && _desktopTask == null) return;
    await _stopDesktopWorker();
    if (status == null ||
        !ref.mounted ||
        _rollingBack ||
        state.value?.desktop?.step == DesktopEngineStep.installed) {
      return;
    }
    _updateDesktop(
      status.offer == null ? null : DesktopEngineStep.available,
      offer: status.offer,
      error: 'runtime_download_cancelled',
    );
  }

  Future<void> _check({required bool manual}) async {
    final current = state.value;
    if (_checking ||
        current == null ||
        (!manual && !current.preferences.automatic)) {
      return;
    }
    if (current.android?.enabled == true) {
      try {
        if (manual) {
          await performAndroid(AndroidEngineAction.check);
        } else {
          await _automaticAndroidUpdate();
        }
      } finally {
        if (ref.mounted && state.value?.preferences.automatic == true) {
          _schedule(state.value!.preferences.interval);
        }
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
    var reading = false;
    _androidPoll = Timer.periodic(const Duration(milliseconds: 350), (
      timer,
    ) async {
      if (!ref.mounted) {
        timer.cancel();
        return;
      }
      final current = state.value?.android;
      if (_androidTask == null &&
          current?.state != 'trial_activation' &&
          current?.operation == null) {
        timer.cancel();
        return;
      }
      if (reading) return;
      reading = true;
      try {
        final snapshot = await ref.read(androidEngineUpdatesProvider)?.status();
        if (snapshot != null && timer.isActive) _updateAndroid(snapshot);
      } on Exception {
        timer.cancel();
      } finally {
        reading = false;
      }
    });
  }

  Future<AndroidEngineStatus> _invokeAndroid(
    AndroidEngineUpdates android,
    AndroidEngineAction action,
  ) async {
    try {
      final result = await android.perform(action);
      _updateAndroid(result);
      return result;
    } on PlatformException {
      // Native status retains the sanitized failure and actual journal state.
      try {
        if (ref.mounted) _updateAndroid(await android.status());
      } on Exception {
        // Preserve the original action error for retry classification.
      }
      rethrow;
    }
  }

  Future<void> _withAndroidWorker(
    Future<void> Function(AndroidEngineUpdates, Completer<void>) run, {
    bool automatic = false,
    bool maintenance = false,
  }) async {
    final android = ref.read(androidEngineUpdatesProvider);
    if (android == null ||
        _androidTask != null ||
        _androidCancellation != null ||
        (_androidMaintenance && !maintenance) ||
        state.value?.android?.enabled != true) {
      return;
    }
    final interrupt = Completer<void>();
    _androidInterrupt = interrupt;
    _androidAutomatic = automatic;
    final task = Future<void>.microtask(() async {
      try {
        if (!interrupt.isCompleted) await run(android, interrupt);
      } on Exception {
        // Native action errors are projected through status by _invokeAndroid.
        // A disappearing channel must not leave an unhandled timer exception.
      }
    });
    _androidTask = task;
    _pollAndroid();
    try {
      await task;
    } finally {
      _androidPoll?.cancel();
      _androidTask = null;
      _androidInterrupt = null;
      _androidAutomatic = false;
      if (ref.mounted && state.value?.android?.state == 'trial_activation') {
        _pollAndroid();
      }
    }
  }

  Future<void> _automaticAndroidUpdate() => _withAndroidWorker((
    android,
    interrupt,
  ) async {
    final delays = ref.read(androidUpdateRetryDelaysProvider);
    for (var attempt = 0; !interrupt.isCompleted; attempt++) {
      if (!ref.mounted || state.value?.preferences.automatic != true) return;
      try {
        final snapshot = await android.status();
        _updateAndroid(snapshot);
        if (interrupt.isCompleted ||
            !snapshot.enabled ||
            snapshot.state == 'trial_activation') {
          return;
        }
        if (snapshot.operation != null) {
          throw PlatformException(code: 'update_busy');
        }
        if (snapshot.requiresRestart) {
          // A previously committed change may outlive an interrupted reload.
          // Resume activation, never download or publish it again.
          await _invokeAndroid(android, AndroidEngineAction.reload);
          return;
        }
        final checked = await _invokeAndroid(
          android,
          AndroidEngineAction.check,
        );
        if (interrupt.isCompleted ||
            !ref.mounted ||
            state.value?.preferences.automatic != true ||
            !checked.enabled ||
            checked.requiresRestart ||
            checked.update == null ||
            checked.updateFailure != null) {
          return;
        }
        await _invokeAndroid(android, AndroidEngineAction.install);
        return; // Native install drains and reloads the private engine process.
      } on PlatformException catch (failure) {
        if (interrupt.isCompleted ||
            attempt >= delays.length ||
            !const {
              'update_busy',
              'network_timeout',
              'network_transient',
            }.contains(failure.code)) {
          return;
        }
        final ready = Completer<void>();
        final timer = Timer(delays[attempt], ready.complete);
        try {
          await Future.any([ready.future, interrupt.future]);
        } finally {
          timer.cancel();
        }
      }
    }
  }, automatic: true);

  void _interruptAndroid() {
    final interrupt = _androidInterrupt;
    if (interrupt != null && !interrupt.isCompleted) interrupt.complete();
  }

  Future<void> _cancelNativeAndroid(
    AndroidEngineUpdates android, {
    bool publish = true,
  }) async {
    try {
      final snapshot = await android.perform(AndroidEngineAction.cancel);
      if (publish && ref.mounted) _updateAndroid(snapshot);
    } on Exception {
      // The native worker may already have finished or the channel may be gone.
    }
  }

  Future<void> _stopAndroidWorker() async {
    if (_androidCancellation case final pending?) return pending;
    final android = ref.read(androidEngineUpdatesProvider);
    if (android == null) return;
    final task = _androidTask;
    _interruptAndroid();
    final cancellation = () async {
      await _cancelNativeAndroid(android);
      await task;
      if (ref.mounted) {
        try {
          _updateAndroid(await android.status());
        } on Exception {
          // Keep the last known native state.
        }
      }
    }();
    _androidCancellation = cancellation;
    try {
      await cancellation;
    } finally {
      _androidCancellation = null;
    }
  }

  Future<void> performAndroid(AndroidEngineAction action) async {
    if (action == AndroidEngineAction.cancel) {
      await _stopAndroidWorker();
      return;
    }
    if (action == AndroidEngineAction.rollback ||
        action == AndroidEngineAction.restore) {
      if (_androidMaintenance) return;
      _androidMaintenance = true;
      try {
        await _stopAndroidWorker();
        if (!ref.mounted) return;
        await _withAndroidWorker((android, _) async {
          await _invokeAndroid(android, action);
        }, maintenance: true);
      } finally {
        _androidMaintenance = false;
        if (ref.mounted && state.value?.preferences.automatic == true) {
          _schedule(state.value!.preferences.interval);
        }
      }
      return;
    }
    await _withAndroidWorker((android, _) async {
      await _invokeAndroid(android, action);
    });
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
    if (_rollingBack) return;
    _rollingBack = true;
    try {
      if (_desktopTask != null ||
          state.value?.desktop?.step == DesktopEngineStep.deferred) {
        await _stopDesktopWorker();
        _updateDesktop(null);
      }
      if (!ref.mounted) return;
      await ref.read(engineUpdateServiceProvider).rollback();
      if (!ref.mounted) return;
      ref.invalidate(engineInventoryProvider);
      if (state.value?.desktop?.step == DesktopEngineStep.installed) {
        _updateDesktop(null);
      }
    } finally {
      _rollingBack = false;
      if (ref.mounted &&
          ref.read(desktopRuntimeDownloaderProvider) != null &&
          state.value?.preferences.automatic == true) {
        _schedule(state.value!.preferences.interval);
      }
    }
  }
}
