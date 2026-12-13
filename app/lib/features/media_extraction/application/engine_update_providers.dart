import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/features/settings/data/settings_storage.dart';
import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';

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

typedef EngineUpdateState = ({
  EngineUpdatePreferences preferences,
  EngineReleaseCheck? check,
  bool checking,
});

final engineUpdatesProvider =
    AsyncNotifierProvider<EngineUpdatesController, EngineUpdateState>(
      EngineUpdatesController.new,
    );

class EngineUpdatesController extends AsyncNotifier<EngineUpdateState> {
  Timer? _timer;
  bool _checking = false;
  late SettingsStorage _storage;

  @override
  Future<EngineUpdateState> build() async {
    _storage = SettingsStorage(ref.watch(discoveryProvider).repository);
    ref.onDispose(() => _timer?.cancel());
    final preferences = await _storage.readEngineUpdates();
    if (ref.mounted && preferences.automatic) _schedule(Duration.zero);
    return (preferences: preferences, check: null, checking: false);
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
    ));
    _timer?.cancel();
    if (preferences.automatic) _schedule(Duration.zero);
  }

  Future<void> checkNow() => _check(manual: true);

  Future<void> _check({required bool manual}) async {
    final current = state.value;
    if (_checking ||
        current == null ||
        (!manual && !current.preferences.automatic)) {
      return;
    }
    _checking = true;
    final service = ref.read(engineUpdateServiceProvider);
    state = AsyncData((
      preferences: current.preferences,
      check: current.check,
      checking: true,
    ));
    try {
      final result = await service.check(
        manual: manual,
        automatic: current.preferences.automatic,
        interval: current.preferences.interval,
      );
      if (!ref.mounted) return;
      final preferences = state.value?.preferences ?? current.preferences;
      state = AsyncData((
        preferences: preferences,
        check: result,
        checking: false,
      ));
      if (preferences.automatic) _schedule(preferences.interval);
    } finally {
      _checking = false;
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
    if (ref.mounted) ref.invalidate(engineInventoryProvider);
  }
}
