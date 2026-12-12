import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';

/// Commands shared by detail pages, search rows and future library entries.
class ItemActionsController {
  final Discovery _session;
  const ItemActionsController(this._session);

  String keyFor(MusicItem item) => _session.keyFor(item);

  DetailEntry entryFor(MusicItem item) => _session.entryFor(item);
  DetailEntry open(MusicItem item) => _session.open(item);

  Future<void> clear(DetailEntry entry) => _session.clearCached(
    CacheSelection(CacheCategory.values.toSet(), item: entry.item),
  );

  String report(DetailEntry entry) => const JsonEncoder.withIndent('  ').convert({
    'selection': entry.item.toJson(),
    'disk_snapshot': entry.cached,
    'identity': entry.snapshot?['identity'],
    'providers': entry.snapshot?['providers'],
    'events': _session.diagnostics
        .where((e) => e['entity_key'] == entry.key)
        .toList(),
  });

  Future<void> refresh(DetailEntry entry, String action) {
    final mode = switch (action) {
      'scratch' => IdentityResolutionMode.revalidate,
      'missing' => IdentityResolutionMode.missingOnly,
      _ => IdentityResolutionMode.knownOnly,
    };
    return entry.load(
      mode: mode,
      target: providerNames.containsKey(action) ? action : null,
    );
  }
}

final itemActionsControllerProvider = Provider<ItemActionsController>(
  (ref) => ItemActionsController(ref.watch(discoveryProvider)),
);
