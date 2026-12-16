import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/localization/locale_preference.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/features/playback/presentation/playback_error_labels.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extractor.dart';
import 'package:tunehub_app/shared/localization/app_locale.dart';

void main() {
  test('locale preferences validate and normalize stored tags', () {
    expect(LocalePreference.normalize('system'), 'system');
    expect(LocalePreference.normalize('FA-ir'), 'fa-IR');
    expect(LocalePreference.normalize('zh-hant-tw'), 'zh-Hant-TW');
    for (final invalid in [null, 1, '', 'fa_IR', 'en-foo', '../fa']) {
      expect(LocalePreference.normalize(invalid), 'en');
    }
  });

  test('explicit and system locale selection use supported resources', () {
    expect(explicitAppLocale('system'), isNull);
    expect(explicitAppLocale('fa-IR'), const Locale('fa'));
    expect(explicitAppLocale('zz'), const Locale('en'));
    expect(localeSelectionValue('zz'), 'en');
    expect(localeSelectionValue('system'), 'system');
    final supported = AppLocalizations.supportedLocales;
    expect(resolveAppLocale([const Locale('fa', 'IR')], supported),
        const Locale('fa'));
    expect(resolveAppLocale([const Locale('zz', 'IR')], supported),
        const Locale('en'));
    expect(resolveAppLocale([const Locale('zz'), const Locale('fa')], supported),
        const Locale('fa'));
    expect(resolveAppLocale(null, supported), const Locale('en'));
  });

  test('ARB message keys match the English template for each exposed locale',
      () async {
    Set<String> keys(String code) =>
        (jsonDecode(File('lib/l10n/app_$code.arb').readAsStringSync())
                as Map<String, dynamic>)
            .keys
            .where((key) => !key.startsWith('@'))
            .toSet();
    final template = keys('en');
    for (final locale in AppLocalizations.supportedLocales) {
      expect(keys(locale.toLanguageTag()), template);
      final messages = await AppLocalizations.delegate.load(locale);
      expect(messages.language, isNotEmpty);
    }
    final english = await AppLocalizations.delegate.load(const Locale('en'));
    final persian = await AppLocalizations.delegate.load(const Locale('fa'));
    expect(english.settings, 'Settings');
    expect(persian.settings, 'تنظیمات');
  });

  test('generated ICU messages format counts and parameters', () async {
    final english = await AppLocalizations.delegate.load(const Locale('en'));
    final persian = await AppLocalizations.delegate.load(const Locale('fa'));
    expect(english.cacheEntries(1), '1 entry');
    expect(english.cacheEntries(2), '2 entries');
    expect(english.engineHours(1), '1 hour');
    expect(english.engineHours(2), '2 hours');
    expect(english.cacheEntriesAndBytes(2, 1000), '2 entries · 1,000 B');
    expect(persian.cacheEntries(2), contains('مورد'));
    expect(english.retryProvider('YouTube'), 'Retry · YouTube');
    expect(persian.retryProvider('YouTube'), 'تلاش دوباره · YouTube');
  });

  test('every stable extraction failure has localized presentation', () async {
    final english = await AppLocalizations.delegate.load(const Locale('en'));
    final persian = await AppLocalizations.delegate.load(const Locale('fa'));
    const codes = [
      'bot_confirmation',
      'authentication_required',
      'age_restricted',
      'geo_restricted',
      'rate_limited',
      'private_video',
      'members_only',
      'video_unavailable',
      'tls_error',
      'network_timeout',
      'network_error',
      'no_formats',
      'preview_only',
      'extractor_parse_error',
      'access_denied',
      'service_unavailable',
      'http_error',
      'javascript_runtime_error',
      'busy',
      'timeout',
      'unsupported_source',
      'provider_disabled',
      'policy_changed',
      'playlist_not_supported',
      'track_required',
      'source_missing',
      'cookies_not_supported',
      'cookie_file_missing',
      'python_init_failed',
      'engine_start_failed',
      'version_mismatch',
      'engine_initialization_failed',
      'output_limit',
      'invalid_json',
      'unknown',
    ];
    for (final code in codes) {
      expect(extractionErrorLabel(english, code), ExtractionException(code).message);
      expect(extractionErrorLabel(persian, code), isNotEmpty);
      expect(extractionErrorLabel(persian, code), isNot(extractionErrorLabel(english, code)));
    }
    expect(extractionErrorLabel(english, 'private-diagnostic-payload'),
        english.extractionUnknown);
  });

  test('ARB descriptions and placeholder names match across exposed locales', () {
    Map<String, dynamic> arb(String code) => jsonDecode(
        File('lib/l10n/app_$code.arb').readAsStringSync()) as Map<String, dynamic>;
    Set<String> placeholders(String message) => RegExp(r'\{([a-zA-Z][a-zA-Z0-9_]*)\s*(?:,|\})')
        .allMatches(message).map((match) => match.group(1)!).toSet();
    final template = arb('en');
    for (final entry in template.entries.where((e) => !e.key.startsWith('@'))) {
      final metadata = template['@${entry.key}'] as Map<String, dynamic>;
      expect(metadata['description'], isNotEmpty, reason: entry.key);
      final declared = (metadata['placeholders'] as Map<String, dynamic>? ?? {}).keys.toSet();
      expect(placeholders(entry.value as String), declared, reason: entry.key);
      for (final locale in AppLocalizations.supportedLocales) {
        expect(placeholders(arb(locale.toLanguageTag())[entry.key] as String),
            declared, reason: '${locale.toLanguageTag()}: ${entry.key}');
      }
    }
  });

  test('legacy inline translation helper is absent from app source', () {
    for (final entry in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!entry.path.endsWith('.dart') ||
          entry.path.replaceAll('\\', '/').contains('/l10n/generated/')) {
        continue;
      }
      expect(RegExp(r'\btr\s*\(').hasMatch(entry.readAsStringSync()),
          isFalse, reason: entry.path);
    }
  });
}
