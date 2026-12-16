import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/playback/application/quality_preferences.dart';
import 'package:tunehub_app/features/playback/domain/quality_policy.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';
import 'package:tunehub_app/shared/widgets/brand_dropdown.dart';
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

import '../../offline_media/presentation/offline_media_page.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final policy = ref.watch(providerPolicyControllerProvider);
    final preferences = ref.watch(preferencesControllerProvider);
    final commands = ref.read(providerPolicyControllerProvider.notifier);
    final prefs = ref.read(preferencesControllerProvider.notifier);
    final activeProvider = ref.watch(playbackControllerProvider.select((view) =>
        view.phase == PlaybackPhase.idle || view.phase == PlaybackPhase.failed ||
        view.phase == PlaybackPhase.completed ? null : view.request?.source.provider));
    return Scaffold(
      appBar: AppBar(actions: const [OfflineMediaButton()], title: Text(l.settings)),
      body: SafeArea(child: Center(child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          key: const PageStorageKey('settings-scroll'),
          padding: const EdgeInsets.all(BrandSpace.lg),
          children: [
            _SettingsGroup(title: l.settingsAppearance, children: [
              BrandChoiceSetting(title: l.theme, child: BrandDropdown<ThemeMode>(
                key: const Key('theme-setting'),
                label: l.theme,
                value: preferences.theme,
                items: [
                  DropdownMenuItem(value: ThemeMode.system, child: Text(l.systemTheme)),
                  DropdownMenuItem(value: ThemeMode.light, child: Text(l.lightTheme)),
                  DropdownMenuItem(value: ThemeMode.dark, child: Text(l.darkTheme)),
                ],
                onChanged: (mode) => prefs.update(theme: mode),
              )),
              BrandChoiceSetting(title: l.language, child: BrandDropdown<String>(
                key: const Key('language-setting'),
                label: l.language,
                value: localeSelectionValue(preferences.localeTag),
                items: [
                  DropdownMenuItem(value: LocalePreference.system, child: Text(l.systemLanguage)),
                  for (final locale in AppLocalizations.supportedLocales)
                    DropdownMenuItem(value: locale.toLanguageTag(), child: Text(nativeLanguageName(locale))),
                ],
                onChanged: (value) {
                  if (value != null) prefs.update(localeTag: value);
                },
              )),
            ]),
            _SettingsGroup(title: l.settingsMusicSources, children: [
              Padding(padding: const EdgeInsets.all(BrandSpace.md),
                child: Text(l.providerPriorityHint)),
              ReorderableListView(
                shrinkWrap: true,
                primary: false,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                onReorderItem: commands.reorder,
                children: [
                  for (final (index, provider) in policy.priority.indexed)
                    Column(key: ValueKey(provider), children: [
                      SwitchListTile(
                        key: ValueKey(('provider-toggle', provider)),
                        secondary: ProviderMark(provider: provider, muted: !policy.enabled.contains(provider)),
                        title: Text(providerNames[provider] ?? provider),
                        subtitle: Text([
                          provider == 'Spotify' ? l.providerMetadataRole : l.providerPlaybackRole,
                          if (activeProvider == provider) l.providerInUse,
                        ].join('\n')),
                        value: policy.enabled.contains(provider),
                        onChanged: (value) async {
                          final view = ref.read(playbackControllerProvider);
                          if (!value && view.request?.source.provider == provider &&
                              view.phase != PlaybackPhase.failed && view.phase != PlaybackPhase.completed) {
                            final confirmed = await showDialog<bool>(
                              context: context,
                              builder: (dialog) => AlertDialog(
                                title: Text(l.disablePlayingProvider(providerNames[provider] ?? provider)),
                                content: Text(l.disablePlayingProviderHint),
                                actions: [
                                  TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(l.cancel)),
                                  FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(l.confirm)),
                                ],
                              ),
                            );
                            if (confirmed != true || !context.mounted) return;
                          }
                          commands.setEnabled(provider, value);
                        },
                      ),
                      Padding(padding: const EdgeInsetsDirectional.only(start: BrandSpace.lg, end: BrandSpace.sm),
                        child: Row(children: [
                          Expanded(child: Text(l.providerPriorityPosition(index + 1),
                              style: Theme.of(context).textTheme.labelMedium)),
                          IconButton(
                            key: ValueKey(('provider-up', provider)),
                            tooltip: l.moveProviderEarlier(providerNames[provider] ?? provider),
                            onPressed: index == 0 ? null : () => commands.reorder(index, index - 1),
                            icon: const Icon(AppIcons.priorityUp),
                          ),
                          IconButton(
                            key: ValueKey(('provider-down', provider)),
                            tooltip: l.moveProviderLater(providerNames[provider] ?? provider),
                            onPressed: index == policy.priority.length - 1 ? null : () => commands.reorder(index, index + 1),
                            icon: const Icon(AppIcons.priorityDown),
                          ),
                          ReorderableDragStartListener(index: index,
                            child: const SizedBox(width: 48, height: 48, child: Icon(AppIcons.dragHandle))),
                        ]),
                      ),
                      if (index != policy.priority.length - 1) const Divider(),
                    ]),
                ],
              ),
              if (policy.enabled.isEmpty)
                Padding(padding: const EdgeInsets.all(BrandSpace.md),
                  child: Text(l.enableAProviderInSettings)),
            ]),
            _SettingsGroup(title: l.settingsPlayback, children: [
              const _QualityPreferenceSetting(),
              const _PossibleQueueFallbackSetting(),
            ]),
            _SettingsGroup(title: l.storageAndCache, children: [
              ListTile(
                leading: const Icon(AppIcons.database),
                title: Text(l.manageCache),
                subtitle: Text(l.storageSettingsHint),
                trailing: Icon(AppIcons.forward(context)),
                onTap: () => openAppPage(context, AppPage.storage),
              ),
            ]),
            _SettingsGroup(title: l.settingsUpdates, children: [const EngineUpdatesEntry()]),
            _SettingsGroup(title: l.settingsAdvanced, children: [
              ListTile(leading: const Icon(AppIcons.bookmark), title: Text(l.recentlyViewed),
                trailing: Icon(AppIcons.forward(context)),
                onTap: () => openAppPage(context, AppPage.recentlyViewed)),
              ListTile(leading: const Icon(AppIcons.heartbeat), title: Text(l.developerDiagnostics),
                trailing: Icon(AppIcons.forward(context)),
                onTap: () => openAppPage(context, AppPage.diagnostics)),
            ]),
            _SettingsGroup(title: l.settingsAbout, children: [
              const _AboutBuild(),
              ListTile(leading: const Icon(AppIcons.info), title: Text(l.openSourceLicenses),
                trailing: Icon(AppIcons.forward(context)),
                onTap: () => showLicensePage(context: context, applicationName: Brand.name)),
            ]),
          ],
        ),
      ))),
    );
  }
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({required this.title, required this.children});
  final String title;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: BrandSpace.xl),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionHeading(title: title),
      Card(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children)),
    ]),
  );
}

final _packageInfoProvider = FutureProvider<PackageInfo>(
  (ref) => PackageInfo.fromPlatform(),
  retry: (_, _) => null,
);

class _AboutBuild extends ConsumerWidget {
  const _AboutBuild();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final info = ref.watch(_packageInfoProvider);
    final version = info.value?.version.trim();
    final number = info.value?.buildNumber.trim();
    final build = version != null && version.isNotEmpty
        ? (number == null || number.isEmpty ? version : '$version ($number)')
        : null;
    return ListTile(
      title: const Text(Brand.name),
      subtitle: info.isLoading ? null : Text(
        build == null ? l.appVersionUnavailable : l.appBuildVersion(build),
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
    return BrandChoiceSetting(
      title: l.defaultPlaybackQuality,
      subtitle: l.qualityPreferenceHint,
      child: BrandDropdown<QualityPreference>(
        key: const Key('default-playback-quality'),
        label: l.defaultPlaybackQuality,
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

class _PossibleQueueFallbackSetting extends ConsumerWidget {
  const _PossibleQueueFallbackSetting();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final preference = ref.watch(possibleQueueFallbackProvider);
    return SwitchListTile(
      key: const Key('possible-queue-fallback'),
      title: Text(l.queuePossibleFallback),
      subtitle: Text(l.queuePossibleFallbackDescription),
      value: preference.value ?? true,
      onChanged: preference.isLoading ? null : (enabled) async {
        try {
          await ref.read(possibleQueueFallbackProvider.notifier).setEnabled(enabled);
        } catch (_) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(l.qualityPreferenceSaveFailed)));
          }
        }
      },
    );
  }
}
