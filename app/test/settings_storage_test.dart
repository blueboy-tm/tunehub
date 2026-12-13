import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/settings/data/settings_storage.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  test(
    'settings storage preserves existing keys and bounds across restart',
    () async {
      final cache = MemoryIdentityCacheStore();
      final preferences = MemoryIdentityCacheStore();
      final repository = LocalRepository(cache, preferences: preferences);
      final settings = SettingsStorage(repository);
      expect(await settings.readPreferences(), isNull);
      expect(await settings.readSearchLimit(), 128);
      expect(await settings.readArtworkLimit(), 64);
      final policy = ProviderSelection(order: ['SC', 'YM'], active: {'SC'});
      await settings.writePreferences(policy, themeName: 'dark', persian: true);
      await settings.writeSearchLimit(999);
      await settings.writeArtworkLimit(1);
      final restored = SettingsStorage(
        LocalRepository(cache, preferences: preferences),
      );
      final record = (await restored.readPreferences())!;
      expect(record.providers.priority, policy.priority);
      expect(record.providers.enabled, {'SC'});
      expect(record.themeName, 'dark');
      expect(record.persian, isTrue);
      expect(await restored.readSearchLimit(), 256);
      expect(await restored.readArtworkLimit(), 8);
      expect(await cache.read('v1:settings:providers'), isNull);
    },
  );
  test(
    'engine checks are opt-in and their interval persists in preferences',
    () async {
      final cache = MemoryIdentityCacheStore();
      final preferences = MemoryIdentityCacheStore();
      final settings = SettingsStorage(
        LocalRepository(cache, preferences: preferences),
      );
      expect(await settings.readEngineUpdates(), (
        automatic: false,
        interval: const Duration(hours: 24),
      ));
      await settings.writeEngineUpdates((
        automatic: true,
        interval: const Duration(days: 999),
      ));
      final restored = SettingsStorage(
        LocalRepository(cache, preferences: preferences),
      );
      expect(await restored.readEngineUpdates(), (
        automatic: true,
        interval: const Duration(days: 7),
      ));
      expect(await cache.read('v1:settings:engine_updates'), isNull);
    },
  );
}
