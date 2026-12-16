import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/widgets/context_actions.dart';
import 'package:tunehub_app/shared/widgets/item_actions.dart';

import '../../settings/application/provider_policy_controller.dart';
import '../application/listening_history_controller.dart';

class ListeningHistoryPage extends ConsumerWidget {
  const ListeningHistoryPage({super.key});

  Future<void> _clear(BuildContext context, WidgetRef ref) async {
    final l = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
      title: Text(l.listeningHistoryClearConfirm),
      content: Text(l.listeningHistoryClearNotice),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(l.cancel)),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(l.confirm)),
      ],
    ));
    if (!context.mounted || confirmed != true) return;
    try {
      await ref.read(listeningHistoryCommandsProvider.notifier).clear();
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(l.libraryWriteFailed)));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final result = ref.watch(listeningHistoryProvider);
    final busy = ref.watch(listeningHistoryCommandsProvider);
    final enabled = ref.watch(providerPolicyControllerProvider).enabled;
    final events = result.asData?.value?.events;
    final localizations = MaterialLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.listeningHistory), actions: [
        TextButton(onPressed: busy || (events?.isEmpty == true) || result.isLoading
            ? null : () => _clear(context, ref), child: Text(l.listeningHistoryClear)),
      ]),
      body: SafeArea(child: Column(children: [
        if (busy) const LinearProgressIndicator(),
        Padding(padding: const EdgeInsets.all(16), child: Text(l.listeningHistoryPrivacy)),
        Expanded(child: result.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) => Center(child: TextButton(
            onPressed: () => ref.invalidate(listeningHistoryProvider),
            child: Text(l.libraryLoadFailedRetry),
          )),
          data: (history) {
            if (history == null || history.events.isEmpty) {
              return Center(child: Text(l.listeningHistoryEmpty));
            }
            return ListView.builder(itemCount: history.events.length,
              itemBuilder: (context, index) {
                final event = history.events[index];
                final item = event.project(enabled);
                final local = event.lastPlayedAt.toLocal();
                final date = localizations.formatMediumDate(local);
                final time = localizations.formatTimeOfDay(TimeOfDay.fromDateTime(local));
                final menu = GlobalKey<ContextActionsButtonState>();
                return GestureDetector(key: ValueKey(event.id),
                  onSecondaryTap: item == null ? null : () => menu.currentState?.open(),
                  child: ListTile(
                  onLongPress: item == null ? null : () => menu.currentState?.open(),
                  trailing: item == null ? null : ItemActions(item: item, menuKey: menu),
                  leading: const Icon(AppIcons.history),
                  title: Text(event.title),
                  subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    if (event.artists.isNotEmpty) Text(event.artists.join(', ')),
                    Text(l.listeningHistoryWhen(date, time)),
                    Text(l.listeningHistorySeconds(event.listenedMs ~/ 1000)),
                    if (item == null) Text(l.playlistTrackUnavailable),
                  ]),
                  onTap: item == null ? null : () => showDetail(context, item),
                ));
              },
            );
          },
        )),
      ])),
    );
  }
}
