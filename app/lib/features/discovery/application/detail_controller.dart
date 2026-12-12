import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'detail_entry.dart';
import 'possible_source_view.dart';

/// Read-only view snapshot; session-owned DetailEntry retains the actual
/// catalog, shared in-flight requests and cache lifetime.
class DetailViewState {
  final MusicItem item;
  final MusicKind kind;
  final String key;
  final bool loading, cached, isStale, canExpand;
  final String? error;
  final Json? snapshot;
  final List<String> retryableProviders;
  final List<String> priority;
  final Set<String> enabled;
  final Map<MusicKind, List<MusicItem>> sections;
  final List<MusicItem> alternateTracks;
  final List<PossibleSourceView> possibleSources;

  DetailViewState.fromEntry(DetailEntry entry)
    : item = entry.visibleItem ??
          MusicItem(kind: entry.seed.kind, name: entry.seed.name),
      kind = entry.item.kind,
      key = entry.key,
      loading = entry.loading,
      cached = entry.cached,
      isStale = entry.isStale,
      canExpand = entry.canExpand,
      error = entry.error,
      snapshot = entry.snapshot == null ? null : Map.unmodifiable(entry.snapshot!),
      retryableProviders = List.unmodifiable(entry.retryableProviders),
      priority = List.unmodifiable(entry.discovery.priority),
      enabled = Set.unmodifiable(entry.discovery.enabled),
      sections = Map.unmodifiable({
        for (final kind in MusicKind.values)
          kind: List<MusicItem>.unmodifiable(entry.rows(kind)),
      }),
      alternateTracks = List.unmodifiable(entry.alternateTracks),
      possibleSources = List.unmodifiable(entry.possibleSources);

  List<MusicItem> rows(MusicKind kind) => sections[kind] ?? const [];
}

final detailControllerProvider = NotifierProvider.autoDispose.family<
    DetailController, DetailViewState, DetailEntry>(DetailController.new);

class DetailController extends Notifier<DetailViewState> {
  final DetailEntry entry;
  DetailController(this.entry);

  @override
  DetailViewState build() {
    void changed() {
      if (ref.mounted) state = DetailViewState.fromEntry(entry);
    }

    entry.addListener(changed);
    entry.discovery.addListener(changed);
    ref.onDispose(() {
      entry.removeListener(changed);
      entry.discovery.removeListener(changed);
    });
    return DetailViewState.fromEntry(entry);
  }

  Future<void> refresh() => entry.load(mode: IdentityResolutionMode.knownOnly);
  Future<void> retry({String? provider}) =>
      entry.load(force: true, target: provider);
  Future<void> loadMore() => entry.load(more: true);
}
