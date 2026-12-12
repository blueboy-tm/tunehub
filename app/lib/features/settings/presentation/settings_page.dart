import 'package:flutter/material.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';

class SettingsScreen extends StatelessWidget {
  final Discovery discovery;
  const SettingsScreen({super.key, required this.discovery});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: discovery,
    builder: (context, _) => Scaffold(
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
                  onReorderItem: (old, next) {
                    final order = discovery.priority.toList();
                    order.insert(next, order.removeAt(old));
                    discovery.updateSettings(order: order);
                  },
                  children: [
                    for (final provider in discovery.priority)
                      SwitchListTile(
                        key: ValueKey(provider),
                        contentPadding: const EdgeInsetsDirectional.only(
                          start: 12,
                          end: 44,
                        ),
                        title: Text(providerNames[provider]!),
                        value: discovery.enabled.contains(provider),
                        onChanged: (value) {
                          final next = {...discovery.enabled};
                          if (value) {
                            next.add(provider);
                          } else {
                            next.remove(provider);
                          }
                          discovery.updateSettings(active: next);
                        },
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
                ListTile(
                  title: Text(tr(context, 'Theme', 'پوسته')),
                  trailing: DropdownButton<ThemeMode>(
                    value: discovery.theme,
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
                    onChanged: (mode) => discovery.updateSettings(mode: mode),
                  ),
                ),
                SwitchListTile(
                  title: const Text('فارسی'),
                  value: discovery.persian,
                  onChanged: (value) =>
                      discovery.updateSettings(usePersian: value),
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
    ),
  );
}
