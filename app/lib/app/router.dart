import 'package:flutter/material.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/features/discovery/presentation/detail_page.dart';
import 'package:tunehub_app/features/settings/presentation/settings_page.dart';
import 'package:tunehub_app/features/cache/presentation/cache_screens.dart';
import 'package:tunehub_app/features/history/presentation/recently_viewed_page.dart';
import 'package:tunehub_app/features/diagnostics/presentation/diagnostics_page.dart';

class TuneHubRouter implements AppNavigation {
  final Discovery discovery;
  const TuneHubRouter(this.discovery);

  @override
  void openPage(BuildContext context, AppPage page) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => switch (page) {
        AppPage.settings => SettingsScreen(discovery: discovery),
        AppPage.storage => StorageScreen(discovery: discovery),
        AppPage.recentlyViewed => RecentlyViewed(discovery: discovery),
        AppPage.diagnostics => DiagnosticsScreen(discovery: discovery),
      },
    ));
  }

  @override
  void openDetail(BuildContext context, DetailEntry entry) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => DetailScreen(discovery: discovery, entry: entry),
    ));
  }
}
