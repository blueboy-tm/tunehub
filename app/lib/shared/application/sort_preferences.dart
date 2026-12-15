import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/shared/domain/catalog_sort.dart';

/// Session-only view preferences, independent of provider policy and cache.
final sortPreferencesProvider =
    NotifierProvider<SortPreferences, Map<Object, MusicSort>>(SortPreferences.new);

class SortPreferences extends Notifier<Map<Object, MusicSort>> {
  @override
  Map<Object, MusicSort> build() => const {};

  void select(Object view, MusicSort sort) {
    if ((state[view] ?? MusicSort.original) == sort) return;
    final next = {...state};
    if (sort == MusicSort.original) {
      next.remove(view);
    } else {
      next[view] = sort;
    }
    state = Map.unmodifiable(next);
  }
}

/// Route-local progressive projection cache; no persisted data is changed.
class CatalogSortProjection {
  final _published = <Object, (MusicSort, List<CatalogSortRow>)>{};
  bool busy = false;
  bool pending = false;

  List<CatalogSortRow> project(Object scope, List<CatalogSortRow> rows, MusicSort sort) {
    final previous = _published.remove(scope);
    if (_published.length >= 24) _published.remove(_published.keys.first);
    final target = sortCatalog(rows, sort);
    if (busy && previous != null && previous.$1 == sort) {
      final deferred = deferCatalogOrder(previous.$2, rows);
      if (deferred.length != target.length ||
          deferred.indexed.any((pair) => pair.$2.id != target[pair.$1].id)) {
        pending = true;
      }
      _published[scope] = (sort, deferred);
      return deferred;
    }
    _published[scope] = (sort, target);
    return target;
  }

  void clear() {
    _published.clear();
    pending = false;
  }
}
