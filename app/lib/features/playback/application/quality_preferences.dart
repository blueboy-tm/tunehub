import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../settings/data/settings_storage.dart';
import '../domain/quality_policy.dart';

final playbackQualityStorageProvider = Provider<SettingsStorage?>((_) => null);

final devicePlaybackProfileProvider = Provider<DevicePlaybackProfile>((_) =>
    switch (defaultTargetPlatform) {
      TargetPlatform.macOS || TargetPlatform.windows || TargetPlatform.linux =>
        DevicePlaybackProfile.desktop,
      _ => DevicePlaybackProfile.conservative,
    });

final qualityPreferenceProvider =
    AsyncNotifierProvider<QualityPreferences, QualityPreference>(QualityPreferences.new);

class QualityPreferences extends AsyncNotifier<QualityPreference> {
  bool _saving = false;
  @override
  Future<QualityPreference> build() async =>
      await ref.watch(playbackQualityStorageProvider)?.readQualityPreference() ??
      QualityPreference.best;

  Future<bool> select(QualityPreference value) async {
    if (state.isLoading || _saving) return false;
    final previous = state.value ?? QualityPreference.best;
    if (previous == value) return true;
    _saving = true;
    try {
      await ref.read(playbackQualityStorageProvider)?.writeQualityPreference(value);
      if (ref.mounted) state = AsyncData(value);
      return true;
    } catch (_) {
      // Keep saved policy on write failure, expose an actionable error to UI.
      if (ref.mounted) state = AsyncData(previous);
      return false;
    } finally {
      _saving = false;
    }
  }
}

final possibleQueueFallbackProvider =
    AsyncNotifierProvider<PossibleQueueFallback, bool>(PossibleQueueFallback.new);

class PossibleQueueFallback extends AsyncNotifier<bool> {
  @override
  Future<bool> build() async =>
      await ref.watch(playbackQualityStorageProvider)?.readPossibleQueueFallback() ?? false;

  Future<void> setEnabled(bool enabled) async {
    if (state.isLoading) return;
    final previous = state;
    state = const AsyncLoading();
    try {
      await ref.read(playbackQualityStorageProvider)?.writePossibleQueueFallback(enabled);
      if (ref.mounted) state = AsyncData(enabled);
    } catch (_) {
      if (ref.mounted) state = previous;
      rethrow;
    }
  }
}
