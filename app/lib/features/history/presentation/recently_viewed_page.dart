import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/history/application/recently_viewed_controller.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/widgets/music_tiles.dart';

class RecentlyViewed extends ConsumerWidget {
  const RecentlyViewed({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final result = ref.watch(recentlyViewedProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context)!.recentlyViewed),
      ),
      body: result.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(child: Text(
          AppLocalizations.of(context)!.couldNotReadHistory,
        )),
        data: (rows) => rows.isEmpty
            ? Center(child: Text(AppLocalizations.of(context)!.noRecentlyViewedItems))
            : ListView(children: [
                for (final row in rows) ItemTile(item: row),
              ]),
      ),
    );
  }
}
