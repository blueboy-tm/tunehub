import 'package:flutter/material.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/discovery/application/detail_entry.dart';
import 'package:tunehub_app/features/discovery/application/item_actions_controller.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';

class ItemActions extends ConsumerWidget {
  final MusicItem item;
  final DetailEntry? entry;
  const ItemActions({
    super.key,
    required this.item,
    this.entry,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selection = ref.watch(providerPolicyControllerProvider);
    final controller = ref.read(itemActionsControllerProvider);
    final labels = {
      if (entry == null && item.kind == MusicKind.track)
        'details': AppLocalizations.of(context)!.viewDetails,
      'refresh': AppLocalizations.of(context)!.refreshDetails,
      'missing': AppLocalizations.of(context)!.resolveMissingSources,
      'scratch': AppLocalizations.of(context)!.searchAgainFromScratch,
      for (final p in selection.priority.where(
        (p) => selection.enabled.contains(p) && item.links.containsKey(p),
      ))
        p: AppLocalizations.of(context)!.refreshProvider(providerNames[p] ?? p),
      'clear': AppLocalizations.of(context)!.clearItemCache,
      'inspect': AppLocalizations.of(context)!.viewDiagnostics,
    };
    return PopupMenuButton<String>(
      tooltip: AppLocalizations.of(context)!.itemActions,
      itemBuilder: (_) => [
        for (final e in labels.entries)
          PopupMenuItem(value: e.key, child: Text(e.value)),
      ],
      onSelected: (action) async {
        if (action == 'details') {
          showDetail(context, item);
          return;
        }
        final detail = entry ?? controller.entryFor(item);
        if (action == 'clear') {
          try {
            await controller.clear(detail);
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    AppLocalizations.of(context)!.itemCacheCleared,
                  ),
                ),
              );
            }
          } catch (_) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text(AppLocalizations.of(context)!.itemCacheClearFailed)));
            }
          }
          return;
        }
        if (action == 'inspect') {
          final report = controller.report(detail);
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                appBar: AppBar(title: Text(labels[action]!)),
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: SelectableText(report),
                ),
              ),
            ),
          );
          return;
        }
        final work = controller.refresh(detail, action);
        if (entry == null) {
          openDetailEntry(context, detail);
        }
        await work;
      },
    );
  }
}
