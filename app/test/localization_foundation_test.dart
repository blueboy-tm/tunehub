import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/localization/locale_preference.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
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
}
