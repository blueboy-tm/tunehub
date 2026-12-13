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

class EngineUpdatesController extends AsyncNotifier<EngineUpdateState> {
  Timer? _timer;
  bool _checking = false;
  bool _androidWorking = false;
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
    ref.onDispose(() {
      _timer?.cancel();
      _androidPoll?.cancel();
      _interruptDesktop();
    });
    final android = ref.watch(androidEngineUpdatesProvider);
    final preferences = await _storage.readEngineUpdates(
      automaticByDefault: ref.read(desktopRuntimeDownloaderProvider) != null,
    );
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
    } else if (_desktopAutomatic) {
      await cancelDesktopUpdate();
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
