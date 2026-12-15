import 'dart:io';

import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';

import '../data/ios_engine_inventory.dart';

typedef EngineReleaseCheck = ({
  DateTime checkedAt,
  String? latest,
  String? error,
});

/// Session-scoped metadata checks. Extraction only uses the runtime store.
class EngineUpdateService {
  EngineUpdateService({
    required this.catalog,
    required this.target,
    required this.readLatest,
    this.desktop,
    this.desktopInstallSupported = true,
    this.readIosEngine,
    this.clock = DateTime.now,
  });

  final Future<RuntimeCatalog> Function() catalog;
  final String target;
  final Future<String> Function() readLatest;
  final Future<DesktopRuntimeStore> Function()? desktop;
  final bool desktopInstallSupported;
  final Future<IosEngineStatus> Function()? readIosEngine;
  final DateTime Function() clock;
  EngineReleaseCheck? _cached;
  Future<EngineReleaseCheck>? _pending;

  EngineReleaseCheck? get cached => _cached;

  Future<EngineReleaseCheck?> check({
    required bool manual,
    required bool automatic,
    required Duration interval,
  }) async {
    if (!manual && !automatic) return _cached;
    final pending = _pending;
    if (pending != null) return pending;
    final cached = _cached;
    final age = cached == null ? null : clock().difference(cached.checkedAt);
    final minimumAge = manual ? const Duration(seconds: 30) : interval;
    if (age != null && !age.isNegative && age < minimumAge) return cached;
    final request = _fetch();
    _pending = request;
    try {
      return await request;
    } finally {
      _pending = null;
    }
  }

  Future<EngineReleaseCheck> _fetch() async {
    String? latest;
    String? error;
    try {
      final tag = await readLatest();
      if (!isRuntimeVersion(tag)) throw const FormatException();
      latest = tag;
    } on RuntimeException catch (failure) {
      error = failure.code == 'update_response_invalid'
          ? failure.code
          : 'update_check_failed';
    } on FormatException {
      error = 'update_response_invalid';
    } on Exception {
      error = 'update_check_failed';
    }
    return _cached = (
      checkedAt: clock().toUtc(),
      latest: latest ?? _cached?.latest,
      error: error,
    );
  }

  Future<RuntimeInventory> inventory() async {
    final pins = await catalog();
    final separator = target.indexOf('-');
    final platform = target.substring(0, separator);
    final architecture = target.substring(separator + 1);
    final loadDesktop = desktop;
    if (loadDesktop == null) {
      final ios = platform == 'ios';
      final observed = ios ? await readIosEngine?.call() : null;
      final bundled = ios ? pins.mobile : pins.android;
      final active = !ios || (observed?.versions == bundled &&
          observed?.jscAdapterVersion == pins.iosJscAdapterVersion) ? bundled : null;
      return RuntimeInventory(
        platform: platform,
        architecture: architecture,
        bundled: bundled,
        active: active,
        integrity: active == null
            ? RuntimeIntegrity.unavailable
            : RuntimeIntegrity.appPackaged,
        strategy: UpdateStrategy.signedApplication,
        applicationBuild: observed?.applicationBuild,
        javetVersion: ios ? null : pins.androidJavetVersion,
        jscAdapterVersion: ios ? pins.iosJscAdapterVersion : null,
      );
    }

    var bundled = pins.desktop;
    RuntimeVersions? active;
    var integrity = RuntimeIntegrity.unavailable;
    try {
      final store = await loadDesktop();
      try {
        final verified = await store.bundled();
        bundled = (
          ytDlp: verified.ytDlpVersion,
          python: null,
          deno: verified.denoVersion,
          quickJs: null,
          ejs:
              verified.ejsVersion ??
              (verified.ytDlpVersion == pins.desktop.ytDlp
                  ? pins.desktop.ejs
                  : null),
        );
      } on RuntimeException {
        // Keep packaged inventory visible even if the bundled fallback is corrupt.
      }
      final selected = await store.inspect();
      active =
          selected.runtime.ejsVersion == null &&
              selected.runtime.ytDlpVersion == bundled.ytDlp
          ? bundled
          : selected.runtime.versions;
      integrity = selected.recovered
          ? RuntimeIntegrity.recovered
          : RuntimeIntegrity.verified;
    } on RuntimeException catch (failure) {
      if (failure.code == 'runtime_busy') rethrow;
    }
    return RuntimeInventory(
      platform: platform,
      architecture: architecture,
      bundled: bundled,
      active: active,
      integrity: integrity,
      strategy: desktopInstallSupported
          ? UpdateStrategy.reviewedDesktopBundle
          : UpdateStrategy.signedApplication,
    );
  }

  Future<UpdateCompatibility> compatibility(
    RuntimeInventory inventory,
    String? latest,
  ) async {
    final installed = inventory.active ?? inventory.bundled;
    if (latest == null) return UpdateCompatibility.unknown;
    if (compareRuntimeVersions(latest, installed.ytDlp) <= 0) {
      return UpdateCompatibility.current;
    }
    if (inventory.strategy == UpdateStrategy.signedApplication) {
      return UpdateCompatibility.appUpdateRequired;
    }
    final releases = await _approvedFor(inventory);
    final approved = releases.any(
      (release) => compareRuntimeVersions(release.versions.ytDlp, latest) == 0,
    );
    return approved
        ? UpdateCompatibility.approved
        : UpdateCompatibility.reviewRequired;
  }

  Future<Iterable<ApprovedRuntime>> _approvedFor(
    RuntimeInventory inventory,
  ) async {
    if (inventory.strategy != UpdateStrategy.reviewedDesktopBundle) return [];
    final pins = await catalog();
    return pins.approved.values.where(
      (release) =>
          release.target == target ||
          (inventory.platform == 'macos' &&
              release.target == 'macos-universal'),
    );
  }

  Future<ApprovedRuntime?> approvedUpdate(RuntimeInventory inventory) async {
    final active = inventory.active ?? inventory.bundled;
    ApprovedRuntime? best;
    for (final release in await _approvedFor(inventory)) {
      final version = best?.versions.ytDlp ?? active.ytDlp;
      if (compareRuntimeVersions(release.versions.ytDlp, version) > 0) {
        best = release;
      }
    }
    return best;
  }

  Future<void> install(Directory source, String manifestDigest) async {
    final loadDesktop = desktop;
    if (loadDesktop == null || !desktopInstallSupported) {
      throw const RuntimeException('runtime_requires_app_update');
    }
    await (await loadDesktop()).install(source, manifestDigest);
  }

  Future<void> rollback() async {
    final loadDesktop = desktop;
    if (loadDesktop == null) {
      throw const RuntimeException('runtime_requires_app_update');
    }
    await (await loadDesktop()).rollback();
  }
}
