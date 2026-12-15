import 'package:tunehub_app/core/localization/locale_preference.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';

typedef StoredPreferences = ({
  ProviderSelection providers,
  String? themeName,
  String localeTag,
  bool persian,
});

typedef EngineUpdatePreferences = ({bool automatic, Duration interval});

/// Durable user preferences. These records are never owned by cache clearing.
/// Keep the existing key/schema so upgrades preserve user settings.
class SettingsStorage {
  final LocalRepository repository;
  const SettingsStorage(this.repository);

  static int boundSearch(int entries) => entries.clamp(16, 256);
  static int boundArtwork(int mib) => mib.clamp(8, 128);

  static int _boundUpdateHours(int hours) => hours.clamp(6, 168);

  Future<EngineUpdatePreferences> readEngineUpdates({
    bool automaticByDefault = false,
  }) async {
    final saved = await repository.read(Collection.settings, 'engine_updates');
    final hours = saved?['interval_hours'];
    return (
      automatic: saved == null
          ? automaticByDefault
          : saved['automatic'] == true,
      interval: Duration(hours: _boundUpdateHours(hours is int ? hours : 24)),
    );
  }

  Future<void> writeEngineUpdates(EngineUpdatePreferences preferences) =>
      repository.write(Collection.settings, 'engine_updates', {
        'automatic': preferences.automatic,
        'interval_hours': _boundUpdateHours(preferences.interval.inHours),
      });

  Future<StoredPreferences?> readPreferences() async {
    final saved = await repository.read(Collection.settings, 'providers');
    if (saved == null) return null;
    final localeTag = LocalePreference.readRecord(saved);
    return (
      providers: ProviderSelection(
        order: (saved['order'] as List? ?? []).whereType<String>(),
        active: (saved['enabled'] as List?)?.whereType<String>(),
      ),
      themeName: saved['theme'] is String ? saved['theme'] as String : null,
      localeTag: localeTag,
      persian: LocalePreference.isPersian(localeTag),
    );
  }

  Future<void> writePreferences(
    ProviderSelection providers, {
    required String themeName,
    String? localeTag,
    // Temporary compatibility for existing callers during 6.1A migration.
    bool? persian,
  }) {
    final preference = LocalePreference.normalize(
      localeTag ?? (persian == null
          ? LocalePreference.system
          : LocalePreference.fromLegacy(persian)),
    );
    return repository.write(Collection.settings, 'providers', {
      ...providers.toJson(),
      'theme': themeName,
      'locale_tag': preference,
      // Preserve the old field for older builds; locale_tag is authoritative.
      'persian': LocalePreference.isPersian(preference),
    });
  }

  Future<int> readSearchLimit() async {
    final saved = await repository.read(Collection.settings, 'search_cache');
    return boundSearch(saved?['entries'] as int? ?? 128);
  }

  Future<int> readArtworkLimit() async {
    final saved = await repository.read(Collection.settings, 'artwork');
    return boundArtwork(saved?['memory_mib'] as int? ?? 64);
  }

  Future<void> writeSearchLimit(int entries) => repository.write(
    Collection.settings,
    'search_cache',
    {'entries': boundSearch(entries)},
  );

  Future<void> writeArtworkLimit(int mib) => repository.write(
    Collection.settings,
    'artwork',
    {'memory_mib': boundArtwork(mib)},
  );
}
