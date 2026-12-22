import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/discovery/application/detail_entry.dart';
import 'package:tunehub_app/features/discovery/application/item_actions_controller.dart';

enum AppPage {
  settings,
  storage,
  engineUpdates,
  recentlyViewed,
  listeningHistory,
  diagnostics,
  nowPlaying,
  downloads,
}

/// Routing contract. The composition root supplies page builders; shared
/// widgets and feature pages do not import each other's presentation code.
abstract interface class AppNavigation {
  Future<void> openPage(BuildContext context, AppPage page);
  void openDetail(BuildContext context, DetailEntry entry);
}

/// Optional composition-root source picker capability. Shared item widgets
/// do not import playback presentation or create routes themselves.
typedef SourcePickerOpener = Future<void> Function(BuildContext context, MusicItem item);
final sourcePickerOpenerProvider = Provider<SourcePickerOpener?>((_) => null);

final navigationProvider = Provider<AppNavigation>((ref) {
  throw StateError('AppNavigation must be supplied by the composition root');
});

AppNavigation _navigation(BuildContext context) =>
    ProviderScope.containerOf(context, listen: false).read(navigationProvider);

Future<void> openAppPage(BuildContext context, AppPage page) =>
    _navigation(context).openPage(context, page);

void openDetailEntry(BuildContext context, DetailEntry entry) =>
    _navigation(context).openDetail(context, entry);

void showDetail(BuildContext context, MusicItem item) {
  final controller = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(itemActionsControllerProvider);
  openDetailEntry(context, controller.open(item));
}
