import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';

/// Read-only UI snapshot of the existing progressive search session.
class SearchViewState {
  final String query;
  final bool searching;
  final String? error;
  final SearchSnapshot? snapshot;
  final List<MusicItem> rows;
  final List<String> history;
  final Set<String> enabled;

  bool get hasProviderFailure => enabled.any((provider) {
    final status = snapshot?.providers[provider]?['status'];
    return status == 'error' || status == 'partial';
  });

  SearchViewState.fromSession(Discovery session)
      : query = session.query,
        searching = session.searching,
        error = session.searchError,
        snapshot = session.search,
        rows = List.unmodifiable(session.searchRows),
        history = List.unmodifiable(session.history),
        enabled = Set.unmodifiable(session.enabled);
}

final searchControllerProvider =
    NotifierProvider<SearchController, SearchViewState>(SearchController.new);

class SearchController extends Notifier<SearchViewState> {
  @override
  SearchViewState build() {
    final session = ref.watch(discoveryProvider);
    void changed() => state = SearchViewState.fromSession(session);
    session.addListener(changed);
    ref.onDispose(() => session.removeListener(changed));
    return SearchViewState.fromSession(session);
  }

  void retry() {
    if (state.query.isEmpty || state.enabled.isEmpty) return;
    ref.read(discoveryProvider).submit(state.query, keepVisible: true);
  }

  String keyFor(MusicItem item) => ref.read(discoveryProvider).keyFor(item);

  void submit(String query) {
    // The text field already submits on change; Enter and whitespace-only
    // edits must not restart an identical in-flight or completed query.
    if (query.trim() == state.query) return;
    ref.read(discoveryProvider).submit(query);
  }

  void lockOrder() => ref.read(discoveryProvider).searchOrderLocked = true;
}
