import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/media_extraction/presentation/engine_updates_page.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/features/settings/application/preferences_controller.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(providerPolicyControllerProvider);
    final preferences = ref.watch(preferencesControllerProvider);
    final policyController = ref.read(providerPolicyControllerProvider.notifier);
    final preferencesController = ref.read(preferencesControllerProvider.notifier);
    return Scaffold(
      appBar: AppBar(title: Text(tr(context, 'Settings', 'تنظیمات'))),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  tr(context, 'Providers', 'سرویس‌ها'),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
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
                        title: Text(providerNames[provider]!),
                        value: policy.enabled.contains(provider),
                        onChanged: (value) =>
                            policyController.setEnabled(provider, value),
                      ),
                  ],
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.storage),
                  title: Text(
                    tr(context, 'Storage & Cache', 'فضای ذخیره‌سازی و حافظه'),
                  ),
                  onTap: () => openAppPage(context, AppPage.storage),
                ),
                const Divider(),
                const EngineUpdatesEntry(),
                const Divider(),
                ListTile(
                  title: Text(tr(context, 'Theme', 'پوسته')),
                  trailing: DropdownButton<ThemeMode>(
                    value: preferences.theme,
                    items: [
                      DropdownMenuItem(
                        value: ThemeMode.system,
                        child: Text(tr(context, 'System', 'سیستم')),
                      ),
                      DropdownMenuItem(
                        value: ThemeMode.light,
                        child: Text(tr(context, 'Light', 'روشن')),
                      ),
                      DropdownMenuItem(
                        value: ThemeMode.dark,
                        child: Text(tr(context, 'Dark', 'تیره')),
                      ),
                    ],
                    onChanged: (mode) => preferencesController.update(theme: mode),
                  ),
                ),
                SwitchListTile(
                  title: const Text('فارسی'),
                  value: preferences.persian,
                  onChanged: (value) =>
                      preferencesController.update(persian: value),
                ),
                ListTile(
                  leading: const Icon(Icons.bookmark_outline),
                  title: Text(tr(context, 'Recently viewed', 'بازدیدهای اخیر')),
                  onTap: () => openAppPage(context, AppPage.recentlyViewed),
                ),
                ListTile(
                  leading: const Icon(Icons.monitor_heart_outlined),
                  title: Text(
                    tr(
                      context,
                      'Developer diagnostics',
                      'عیب‌یابی توسعه‌دهنده',
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right),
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
