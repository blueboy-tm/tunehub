import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import '../../history/application/listening_history_controller.dart';
import '../../library/application/library_dependencies.dart';
import '../../library/application/local_track_attachments.dart';
import '../../library/application/local_track_provider.dart';
import '../../library/application/playlists_controller.dart';
import '../../library/domain/local_track_attachment.dart';
import '../../library/domain/local_track_reference.dart';
import '../../playback/application/playback_selection.dart';
import '../../settings/application/provider_policy_controller.dart';
import 'related_tracks.dart';

final publicChartsProvider = Provider<PublicMusicCharts>(
  (_) => PublicMusicCharts(),
);
typedef ForYouLoader =
    Future<List<MusicItem>> Function(
      List<String> recentQueries,
      bool Function() cancelled,
    );
final forYouLoaderProvider = Provider<ForYouLoader>((ref) {
  return (queries, cancelled) async {
    final policy = ref.read(providerPolicyControllerProvider);
    bool stale() =>
        cancelled() ||
        !ref.mounted ||
        !identical(policy, ref.read(providerPolicyControllerProvider));
    Future<T?> bounded<T>(Future<T>? f) async {
      try {
        return await f?.timeout(const Duration(seconds: 2));
      } catch (_) {
        return null;
      }
    }

    final history = await bounded(
      ref.read(listeningHistoryRepositoryProvider)?.read(),
    );
    final library = await bounded(ref.read(libraryRepositoryProvider)?.read());
    final playlists = await bounded(
      ref.read(playlistRepositoryProvider)?.read(),
    );
    if (stale()) return [];
    final attachments =
        ref.read(localTrackAttachmentsProvider).asData?.value ??
        const <String, String>{};
    final pool = <MusicItem>[];
    final interest = <String, double>{};
    void credit(String artist, double weight) {
      final key = norm(artist);
      if (key.isNotEmpty) interest[key] = (interest[key] ?? 0) + weight;
    }

    final now = DateTime.now();
    final historyItems = <MusicItem>[];
    final events = [...?history?.events]
      ..sort((a, b) => b.lastPlayedAt.compareTo(a.lastPlayedAt));
    for (final e in events.take(100)) {
      final item = e.project(policy.enabled);
      if (item == null) continue;
      historyItems.add(item);
      final age = now.difference(e.lastPlayedAt).inDays.clamp(0, 90);
      final weight = (e.listenedMs / 60000).clamp(.15, 4) / (1 + age / 7);
      for (final a in item.artists) {
        credit(a, weight);
      }
    }
    final entries = [
      ...?library?.entries,
      for (final p in playlists?.playlists ?? [])
        ...p.tracks.map((t) => t.entry),
    ];
    for (final e in entries.take(500)) {
      final item = projectAttachedEntry(
        e,
        policy.enabled,
        policy.priority,
        attachments,
      );
      if (item == null) continue;
      if (item.kind == MusicKind.artist) {
        credit(item.name, 2);
        continue;
      }
      if (item.kind != MusicKind.track && item.kind != MusicKind.album) {
        continue;
      }
      for (final a in item.artists) {
        credit(a, .5);
      }
      if (item.kind == MusicKind.track) pool.add(item);
    }
    final local = <RecommendationCandidate>[];
    for (final item in pool) {
      if (stale()) return [];
      if (personalRecommendation(item, interest, queries.take(20))
          case final candidate?) {
        final source = selectPlaybackSource(item, policy);
        if (source == null) continue;
        if (source.provider == localTrackProvider) {
          try {
            final store = await ref.read(localTrackStoreProvider.future);
            if (stale() || await store.mediaFor(source.url) == null) continue;
          } catch (_) {
            continue;
          }
        }
        local.add(candidate);
      }
    }
    // Explicit refresh queries at most one public history seed, not the search
    // log/profile or the user's identity. The same keyless service handles it.
    final remote = <RecommendationCandidate>[];
    final seeds = [...historyItems]
      ..sort((a, b) {
        double affinity(MusicItem m) => m.artists
            .map(norm)
            .fold<double>(0, (sum, a) => sum + (interest[a] ?? 0));
        return affinity(b).compareTo(affinity(a));
      });
    final seed = seeds.firstOrNull;
    if (seed != null && !stale()) {
      try {
        final items = await ref.read(relatedTracksLoaderProvider)(
          seed,
          null,
          policy,
          historyItems.take(20).toList(),
          stale,
        );
        for (final (i, item) in items.indexed) {
          remote.add(
            RecommendationCandidate(
              item,
              RecommendationReason.personalAffinity,
              .9 / (1 + i * .1),
            ),
          );
        }
      } catch (_) {}
    }
    if (stale()) return [];
    return rankRecommendations(
      [...remote, ...local],
      sameRecording: sharesPlaybackIdentity,
      eligible: (i) =>
          selectPlaybackSource(i, policy) != null ||
          canDiscoverPlayback(i, policy),
      excluded: historyItems.take(5),
      limit: 10,
    ).map((r) => r.item).toList(growable: false);
  };
});
