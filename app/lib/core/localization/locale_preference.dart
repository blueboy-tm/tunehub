/// Durable locale preference, independent of Flutter and generated resources.
/// Accept the language[-Script][-REGION] subset used by app ARB locales.
/// Unknown but well-formed tags remain stored; presentation falls back to en.
abstract final class LocalePreference {
  static const system = 'system';
  static const fallback = 'en';

  static final _tag = RegExp(
    r'^[a-zA-Z]{2,3}(?:-[a-zA-Z]{4})?(?:-(?:[a-zA-Z]{2}|[0-9]{3}))?$',
  );

  static String normalize(Object? value) {
    if (value == system) return system;
    if (value is! String || !_tag.hasMatch(value)) return fallback;
    final parts = value.split('-');
    return [
      parts.first.toLowerCase(),
      for (final part in parts.skip(1))
        if (part.length == 4)
          part[0].toUpperCase() + part.substring(1).toLowerCase()
        else
          part.toUpperCase(),
    ].join('-');
  }

  static String readRecord(Map<String, dynamic> record) =>
      record.containsKey('locale_tag')
          ? normalize(record['locale_tag'])
          : fromLegacy(record['persian'] == true);

  static String fromLegacy(bool persian) => persian ? 'fa' : fallback;

  static bool isPersian(String tag) => tag.split('-').first == 'fa';
}
