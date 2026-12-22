import 'package:flutter/material.dart';
import 'package:tunehub_app/features/discovery/application/detail_entry.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/features/discovery/presentation/detail_page.dart';
import 'package:tunehub_app/features/settings/presentation/settings_page.dart';
import 'package:tunehub_app/features/media_extraction/presentation/engine_updates_page.dart';
import 'package:tunehub_app/features/cache/presentation/cache_screens.dart';
import 'package:tunehub_app/features/history/presentation/recently_viewed_page.dart';
import 'package:tunehub_app/features/history/presentation/listening_history_page.dart';
import 'package:tunehub_app/features/diagnostics/presentation/diagnostics_page.dart';
import 'package:tunehub_app/features/playback/presentation/now_playing_screen.dart';
import 'package:tunehub_app/features/library/presentation/download_manager_page.dart';

class TuneHubRouter implements AppNavigation {
  const TuneHubRouter();

  @override
  Future<void> openPage(BuildContext context, AppPage page) =>
      Navigator.of(context, rootNavigator: page == AppPage.nowPlaying).push(
        MaterialPageRoute<void>(
          builder: (_) => switch (page) {
            AppPage.settings => const SettingsScreen(),
            AppPage.storage => const StorageScreen(),
            AppPage.engineUpdates => const EngineUpdatesScreen(),
            AppPage.recentlyViewed => const RecentlyViewed(),
            AppPage.listeningHistory => const ListeningHistoryPage(),
            AppPage.diagnostics => const DiagnosticsScreen(),
            AppPage.nowPlaying => const NowPlayingScreen(),
            AppPage.downloads => const DownloadManagerPage(),
          },
        ),
      );

  @override
  void openDetail(BuildContext context, DetailEntry entry) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => DetailScreen(entry: entry)));
  }
}
