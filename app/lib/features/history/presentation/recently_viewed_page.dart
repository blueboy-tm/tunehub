import 'package:flutter/material.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/shared/widgets/music_tiles.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';

class RecentlyViewed extends StatelessWidget {
  final Discovery discovery;
  const RecentlyViewed({super.key, required this.discovery});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(tr(context, 'Recently viewed', 'بازدیدهای اخیر')),
    ),
    body: FutureBuilder<List<Json>>(
      future: discovery.repository.list(Collection.recent),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        return ListenableBuilder(
          listenable: discovery,
          builder: (context, _) {
            final rows = [
              for (final row in snapshot.data ?? const <Json>[])
                ?discovery.projectItem(
                  MusicItem.fromRow(
                    MusicKind.values.byName(row['kind'] as String),
                    row,
                  ),
                ),
            ];
            if (rows.isEmpty) {
              return Center(
                child: Text(
                  tr(context, 'No recently viewed items', 'هنوز موردی بازدید نشده'),
                ),
              );
            }
            return ListView(
              children: [
                for (final row in rows) ItemTile(discovery: discovery, item: row),
              ],
            );
          },
        );
      },
    ),
  );
}
