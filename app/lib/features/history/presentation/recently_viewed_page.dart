import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/history/application/recently_viewed_controller.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/shared/widgets/music_tiles.dart';

class RecentlyViewed extends ConsumerWidget {
  const RecentlyViewed({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final result = ref.watch(recentlyViewedProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr(context, 'Recently viewed', 'بازدیدهای اخیر')),
      ),
      body: result.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(child: Text(
          tr(context, 'Could not read history.', 'خواندن تاریخچه ممکن نبود.'),
        )),
        data: (rows) => rows.isEmpty
            ? Center(child: Text(tr(context, 'No recently viewed items',
                'هنوز موردی بازدید نشده')))
            : ListView(children: [
                for (final row in rows) ItemTile(item: row),
              ]),
      ),
    );
  }
}
