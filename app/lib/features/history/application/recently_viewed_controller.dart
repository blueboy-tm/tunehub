import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';

/// Keep history reads separate from policy projection. A provider toggle
/// updates visible rows without rereading or deleting persisted history.
final recentlyViewedRecordsProvider = FutureProvider.autoDispose<List<Json>>(
  (ref) {
    final session = ref.watch(discoveryProvider);
    ref.watch(_recentProjectionRevisionProvider.select((_) => session.recentRevision));
    return session.repository.list(Collection.recent);
  },
);

final _recentProjectionRevisionProvider =
    NotifierProvider.autoDispose<_RecentProjectionRevision, int>(
      _RecentProjectionRevision.new,
    );

class _RecentProjectionRevision extends Notifier<int> {
  @override
  int build() {
    final session = ref.watch(discoveryProvider);
    void changed() {
      if (ref.mounted) state++;
    }
    session.addListener(changed);
    ref.onDispose(() => session.removeListener(changed));
    return 0;
  }
}

List<MusicItem> projectRecentRows(Discovery session, List<Json> rows) => [
  for (final row in rows)
    ?session.projectItem(MusicItem.fromRow(
      MusicKind.values.byName(row['kind'] as String), row,
    )),
];

final recentlyViewedProvider = Provider.autoDispose<AsyncValue<List<MusicItem>>>(
  (ref) {
    final session = ref.watch(discoveryProvider);
    ref.watch(_recentProjectionRevisionProvider);
    return ref.watch(recentlyViewedRecordsProvider).whenData(
      (rows) => projectRecentRows(session, rows),
    );
  },
);
