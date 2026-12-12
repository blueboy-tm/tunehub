part of '../../discovery/presentation/screens.dart';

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
