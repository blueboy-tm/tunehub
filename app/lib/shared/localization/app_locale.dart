import 'package:flutter/widgets.dart';
import 'package:tunehub_app/core/localization/locale_preference.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';

/// Match exact locale, then script, then language. Never match country alone.
/// Respect the order of the user's preferred locales.
Locale resolveAppLocale(
  List<Locale>? preferred,
  Iterable<Locale> supported,
) {
  final locales = supported.toList(growable: false);
  for (final requested in preferred ?? const <Locale>[]) {
    for (final available in locales) {
      if (requested == available) return available;
    }
    if (requested.scriptCode != null) {
      for (final available in locales) {
        if (requested.languageCode == available.languageCode &&
            requested.scriptCode == available.scriptCode) {
          return available;
        }
      }
    }
    for (final available in locales) {
      if (requested.languageCode == available.languageCode) return available;
    }
  }
  return locales.firstWhere(
    (locale) => locale.languageCode == LocalePreference.fallback,
    orElse: () => locales.first,
  );
}

Locale? explicitAppLocale(String preference) {
  final tag = LocalePreference.normalize(preference);
  if (tag == LocalePreference.system) return null;
  final parts = tag.split('-');
  final requested = Locale.fromSubtags(
    languageCode: parts.first,
    scriptCode: parts.length > 1 && parts[1].length == 4 ? parts[1] : null,
    countryCode: parts.length > 1 && parts.last.length != 4
        ? parts.last
        : null,
  );
  return resolveAppLocale([requested], AppLocalizations.supportedLocales);
}

/// Stable selection value for settings even if an old tag is no longer
/// supported. The persisted preference is not overwritten on rendering.
String localeSelectionValue(String preference) =>
    explicitAppLocale(preference)?.toLanguageTag() ?? LocalePreference.system;

String nativeLanguageName(Locale locale) => switch (locale.languageCode) {
  'en' => 'English',
  'fa' => 'فارسی',
  'tr' => 'Türkçe',
  'ar' => 'العربية',
  'es' => 'Español',
  'fr' => 'Français',
  'de' => 'Deutsch',
  'ru' => 'Русский',
  _ => locale.toLanguageTag(),
};
