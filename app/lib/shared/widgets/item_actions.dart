import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';

class ItemActions extends StatelessWidget {
  final Discovery discovery;
  final MusicItem item;
  final DetailEntry? entry;
  const ItemActions({
    super.key,
    required this.discovery,
    required this.item,
    this.entry,
  });

  @override
  Widget build(BuildContext context) {
    final labels = {
      'refresh': tr(context, 'Refresh details', 'به‌روزرسانی جزئیات'),
      'missing': tr(context, 'Resolve missing sources', 'یافتن منابع ناشناخته'),
      'scratch': tr(
        context,
        'Search again from scratch',
        'جستجوی دوباره از ابتدا',
      ),
      for (final p in discovery.priority.where(
        (p) => discovery.enabled.contains(p) && item.links.containsKey(p),
      ))
        p: '${tr(context, "Refresh", "به‌روزرسانی")} ${providerNames[p]}',
      'clear': tr(context, 'Clear item cache', 'پاک کردن حافظهٔ این مورد'),
      'inspect': tr(context, 'View diagnostics', 'مشاهدهٔ عیب‌یابی'),
    };
    return PopupMenuButton<String>(
      tooltip: tr(context, 'Item actions', 'عملیات مورد'),
      itemBuilder: (_) => [
        for (final e in labels.entries)
          PopupMenuItem(value: e.key, child: Text(e.value)),
      ],
      onSelected: (action) async {
        final detail = entry ?? discovery.entryFor(item);
        if (action == 'clear') {
          try {
            await discovery.clearCached(
              CacheSelection(CacheCategory.values.toSet(), item: detail.item),
            );
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    tr(context, 'Item cache cleared', 'حافظهٔ مورد پاک شد'),
                  ),
                ),
              );
            }
          } catch (error) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text('$error')));
            }
          }
          return;
        }
        if (action == 'inspect') {
          final report = const JsonEncoder.withIndent('  ').convert({
            'selection': detail.item.toJson(),
            'disk_snapshot': detail.cached,
            'identity': detail.snapshot?['identity'],
            'providers': detail.snapshot?['providers'],
            'events': discovery.diagnostics
                .where((e) => e['entity_key'] == detail.key)
                .toList(),
          });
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
        final mode = switch (action) {
          'scratch' => IdentityResolutionMode.revalidate,
          'missing' => IdentityResolutionMode.missingOnly,
          _ => IdentityResolutionMode.knownOnly,
        };
        final work = detail.load(
          mode: mode,
          target: providerNames.containsKey(action) ? action : null,
        );
        if (entry == null) {
          openDetailEntry(context, detail);
        }
        await work;
      },
    );
  }
}
