import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/settings/data/settings_storage.dart';
import 'package:tunehub_app/features/playback/domain/quality_policy.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  test('possible queue fallback defaults on and persists explicit choices', () async {
    final cache = MemoryIdentityCacheStore();
    final preferences = MemoryIdentityCacheStore();
    SettingsStorage open() => SettingsStorage(LocalRepository(cache, preferences: preferences));
    expect(await open().readPossibleQueueFallback(), isTrue);
    await open().writePossibleQueueFallback(false);
    expect(await open().readPossibleQueueFallback(), isFalse);
    await open().writePossibleQueueFallback(true);
    expect(await open().readPossibleQueueFallback(), isTrue);
  });

  test('quality preference is durable, separate from caches and defaults safely', () async {
    final cache = MemoryIdentityCacheStore();
    final preferences = MemoryIdentityCacheStore();
    final repository = LocalRepository(cache, preferences: preferences);
    final settings = SettingsStorage(repository);
    expect(await settings.readQualityPreference(), QualityPreference.best);
    await settings.writeQualityPreference(QualityPreference.balanced);
    final restored = SettingsStorage(LocalRepository(cache, preferences: preferences));
    expect(await restored.readQualityPreference(), QualityPreference.balanced);
    expect(await cache.read('v1:settings:playback_quality'), isNull);
    await repository.write(Collection.settings, 'playback_quality', {'preference': 'unsupported'});
    expect(await restored.readQualityPreference(), QualityPreference.best);
  });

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
      await settings.writePreferences(policy, themeName: 'dark', localeTag: 'fa');
      await settings.writeSearchLimit(999);
      await settings.writeArtworkLimit(1);
      final restored = SettingsStorage(
        LocalRepository(cache, preferences: preferences),
      );
      final record = (await restored.readPreferences())!;
      expect(record.providers.priority, policy.priority);
      expect(record.providers.enabled, {'SC'});
      expect(record.themeName, 'dark');
      expect(record.localeTag, 'fa');
      expect((await repository.read(Collection.settings, 'providers'))?['persian'], isTrue);
      expect(await restored.readSearchLimit(), 256);
      expect(await restored.readArtworkLimit(), 8);
      expect(await cache.read('v1:settings:providers'), isNull);
    },
  );
  test('legacy locale migration and explicit system selection survive writes',
      () async {
    final repository = LocalRepository(
      MemoryIdentityCacheStore(),
      preferences: MemoryIdentityCacheStore(),
    );
    final settings = SettingsStorage(repository);
    for (final value in [true, false]) {
      await repository.write(Collection.settings, 'providers', {
        'order': ['SC', 'YM'],
        'enabled': ['SC'],
        'theme': 'dark',
        'persian': value,
      });
      final record = (await settings.readPreferences())!;
      expect(record.localeTag, value ? 'fa' : 'en');
      expect(record.providers.enabled, {'SC'});
      expect(record.themeName, 'dark');
    }
    await repository.write(Collection.settings, 'providers', {
      'persian': true,
      'locale_tag': 'system',
    });
    expect((await settings.readPreferences())!.localeTag, 'system');
    await settings.writePreferences(
      ProviderSelection(order: ['SC', 'YM'], active: {'SC'}),
      themeName: 'dark',
      localeTag: 'FA-ir',
    );
    final restored = (await settings.readPreferences())!;
    expect(restored.localeTag, 'fa-IR');
    expect(restored.providers.enabled, {'SC'});
    expect(restored.themeName, 'dark');
    await repository.write(Collection.settings, 'providers', {
      'persian': true,
      'locale_tag': 123,
    });
    expect((await settings.readPreferences())!.localeTag, 'en');
    await repository.write(Collection.settings, 'providers', {});
    expect((await settings.readPreferences())!.localeTag, 'en');
  });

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
