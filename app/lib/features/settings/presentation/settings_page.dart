import 'package:flutter/material.dart';
import 'package:tunehub_app/features/playback/application/quality_preferences.dart';
import 'package:tunehub_app/features/playback/domain/quality_policy.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/media_extraction/presentation/engine_updates_page.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/features/settings/application/preferences_controller.dart';
import 'package:tunehub_app/core/localization/locale_preference.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/localization/app_locale.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/shared/widgets/brand_assets.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final policy = ref.watch(providerPolicyControllerProvider);
    final preferences = ref.watch(preferencesControllerProvider);
    final policyController = ref.read(providerPolicyControllerProvider.notifier);
    final preferencesController = ref.read(preferencesControllerProvider.notifier);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.settings)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                SectionHeading(title: l10n.providers),
                ReorderableListView(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  onReorderItem: policyController.reorder,
                  children: [
                    for (final provider in policy.priority)
                      SwitchListTile(
                        key: ValueKey(provider),
                        contentPadding: const EdgeInsetsDirectional.only(
                          start: 12,
                          end: 44,
                        ),
                        secondary: ProviderMark(provider: provider, muted: !policy.enabled.contains(provider)),
                        title: Text(providerNames[provider]!),
                        value: policy.enabled.contains(provider),
                        onChanged: (value) =>
                            policyController.setEnabled(provider, value),
                      ),
                  ],
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(AppIcons.database),
                  title: Text(
                    l10n.storageAndCache,
                  ),
                  onTap: () => openAppPage(context, AppPage.storage),
                ),
                const Divider(),
                const EngineUpdatesEntry(),
                const Divider(),
                const _QualityPreferenceSetting(),
                const Divider(),
                ListTile(
                  title: Text(l10n.theme),
                  trailing: DropdownButton<ThemeMode>(
                    value: preferences.theme,
                    items: [
                      DropdownMenuItem(
                        value: ThemeMode.system,
                        child: Text(l10n.systemTheme),
                      ),
                      DropdownMenuItem(
                        value: ThemeMode.light,
                        child: Text(l10n.lightTheme),
                      ),
                      DropdownMenuItem(
                        value: ThemeMode.dark,
                        child: Text(l10n.darkTheme),
                      ),
                    ],
                    onChanged: (mode) => preferencesController.update(theme: mode),
                  ),
                ),
                ListTile(
                  title: Text(l10n.language),
                  trailing: DropdownButton<String>(
                    key: const Key('language-setting'),
                    value: localeSelectionValue(preferences.localeTag),
                    items: [
                      DropdownMenuItem(
                        value: LocalePreference.system,
                        child: Text(l10n.systemLanguage),
                      ),
                      for (final locale in AppLocalizations.supportedLocales)
                        DropdownMenuItem(
                          value: locale.toLanguageTag(),
                          child: Text(nativeLanguageName(locale)),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        preferencesController.update(localeTag: value);
                      }
                    },
                  ),
                ),
                ListTile(
                  leading: const Icon(AppIcons.bookmark),
                  title: Text(l10n.recentlyViewed),
                  onTap: () => openAppPage(context, AppPage.recentlyViewed),
                ),
                ListTile(
                  leading: const Icon(AppIcons.heartbeat),
                  title: Text(
                    l10n.developerDiagnostics,
                  ),
                  trailing: Icon(AppIcons.forward(context)),
                  onTap: () => openAppPage(context, AppPage.diagnostics),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _QualityPreferenceSetting extends ConsumerWidget {
  const _QualityPreferenceSetting();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final preference = ref.watch(qualityPreferenceProvider);
    String label(QualityPreference value) => switch (value) {
      QualityPreference.best => l.qualityBestAvailable,
      QualityPreference.balanced => l.qualityBalanced,
      QualityPreference.dataSaver => l.qualityDataSaver,
    };
    return ListTile(
      title: Text(l.defaultPlaybackQuality),
      subtitle: Text(l.qualityPreferenceHint),
      trailing: DropdownButton<QualityPreference>(
        key: const Key('default-playback-quality'),
        value: preference.value ?? QualityPreference.best,
        items: [for (final value in QualityPreference.values)
          DropdownMenuItem(value: value, child: Text(label(value)))],
        onChanged: preference.isLoading ? null : (value) async {
          if (value == null) return;
          final saved = await ref.read(qualityPreferenceProvider.notifier).select(value);
          if (!saved && context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(l.qualityPreferenceSaveFailed)));
          }
        },
      ),
    );
  }
}
