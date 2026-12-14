import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';

import '../application/engine_update_providers.dart';
import 'engine_settings.dart';
import 'engine_update_ui.dart';

/// Compact, live entry in the general Settings screen.
class EngineUpdatesEntry extends ConsumerWidget {
  const EngineUpdatesEntry({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final updates = ref.watch(engineUpdatesProvider);
    final inventory = ref.watch(engineInventoryProvider);
    return EngineUpdateSummary(
      key: const Key('engine-updates-entry'),
      state: updates.value,
      inventory: inventory.value,
      signedDesktop: ref.watch(desktopRuntimeDownloaderProvider) != null,
      loadFailed: updates.hasError || inventory.hasError,
      onTap: () => openAppPage(context, AppPage.engineUpdates),
    );
  }
}

/// Shares the existing app-lifetime controller; navigating here never
/// constructs a second scheduler or performs an implicit manual check.
class EngineUpdatesScreen extends ConsumerWidget {
  const EngineUpdatesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final updates = ref.watch(engineUpdatesProvider);
    final inventory = ref.watch(engineInventoryProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(context, 'Engine updates', 'به‌روزرسانی موتور'))),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: EngineUpdateSummary(
                    state: updates.value,
                    inventory: inventory.value,
                    signedDesktop: ref.watch(desktopRuntimeDownloaderProvider) != null,
                    loadFailed: updates.hasError || inventory.hasError,
                  ),
                ),
                const SizedBox(height: 12),
                const EngineSettings(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
