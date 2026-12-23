import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../../core/provider_policy/provider_selection.dart';
import '../../history/application/listening_history_controller.dart';
import '../../history/domain/listening_event.dart';
import '../../library/application/saved_items_controller.dart';
import '../../library/domain/library_entry.dart';
import '../../settings/application/provider_policy_controller.dart';
import '../../playback/application/playback_selection.dart';
import 'for_you.dart';
import 'related_tracks.dart';

String _lead(MusicItem item) =>
    item.artists.isEmpty ? '' : norm(item.artists.first);

bool homeItemsMatch(MusicItem a, MusicItem b) =>
    (a.kind == b.kind &&
        a.kind != MusicKind.track &&
        a.links.entries.any((entry) => b.links[entry.key] == entry.value)) ||
    sharesPlaybackIdentity(a, b) ||
    (_lead(a).isNotEmpty &&
        _lead(a) == _lead(b) &&
        norm(a.name) == norm(b.name));

/// Local, deterministic anchors. No genre inferred from an artist's name.
class HomeTastePlan {
  HomeTastePlan(Iterable<MusicItem> seeds)
    : seeds = List.unmodifiable(seeds),
      key = seeds
          .map((s) => [_lead(s), norm(s.name), ...s.links.values].join('|'))
          .join(';');
  final List<MusicItem> seeds;
  final String key;
  @override
  bool operator ==(Object other) => other is HomeTastePlan && other.key == key;
  @override
  int get hashCode => key.hashCode;
}

List<MusicItem> recentHomeTracks(
  ListeningHistory? history,
  ProviderSelection policy,
) {
  final events = [...?history?.events]
    ..sort((a, b) => b.lastPlayedAt.compareTo(a.lastPlayedAt));
  final out = <MusicItem>[];
  for (final e in events) {
    final item = e.project(policy.enabled);
    if (item != null && !out.any((a) => homeItemsMatch(a, item))) out.add(item);
    if (out.length >= 12) break;
  }
  return out;
}

HomeTastePlan homeTastePlan(
  ListeningHistory? history,
  Iterable<MusicItem> saved,
  ProviderSelection policy,
  DateTime now,
) {
  final weights = <String, double>{};
  final representatives = <String, MusicItem>{};
  final best = <String, double>{};
  final events = [...?history?.events]
    ..sort((a, b) => b.lastPlayedAt.compareTo(a.lastPlayedAt));
  for (final e in events.take(200)) {
    final age = now.difference(e.lastPlayedAt).inDays.clamp(0, 90);
    if (age >= 90) continue;
    final item = e.project(policy.enabled);
    if (item == null || _lead(item).isEmpty) continue;
    final lead = _lead(item);
    final weight = (e.listenedMs / 60000).clamp(.15, 4) / (1 + age / 7);
    weights[lead] = (weights[lead] ?? 0) + weight;
    if (weight > (best[lead] ?? 0)) {
      representatives[lead] = item;
      best[lead] = weight;
    }
  }
  for (final item in saved.take(100)) {
    final lead = _lead(item);
    if (item.kind != MusicKind.track ||
        lead.isEmpty ||
        !item.links.keys.any((p) => policy.enabled.contains(p))) {
      continue;
    }
    weights[lead] = (weights[lead] ?? 0) + .25;
    representatives.putIfAbsent(lead, () => item);
  }
  final ordered = weights.keys.toList()
    ..sort((a, b) {
      final order = weights[b]!.compareTo(weights[a]!);
      return order != 0 ? order : a.compareTo(b);
    });
  return HomeTastePlan(ordered.take(8).map((a) => representatives[a]!));
}

class HomeTasteShelf {
  HomeTasteShelf(this.seed, Iterable<MusicItem> tracks)
    : tracks = List.unmodifiable(tracks);
  final MusicItem seed;
  final List<MusicItem> tracks;
}

/// Merge tastes only when actual recommendations corroborate the affinity.
/// A single overlapping artist is insufficient to collapse distinct tastes.
List<HomeTasteShelf> groupHomeShelves(Iterable<HomeTasteShelf> raw) {
  final out = <HomeTasteShelf>[];
  Set<String> artists(HomeTasteShelf s) =>
      s.tracks.map(_lead).where((a) => a.isNotEmpty).toSet();
  for (final shelf in raw) {
    if (shelf.tracks.isEmpty) continue;
    final incoming = artists(shelf);
    final related = out.indexWhere((prior) {
      final existing = artists(prior);
      return existing.intersection(incoming).length >= 2 ||
          (existing.contains(_lead(shelf.seed)) &&
              incoming.contains(_lead(prior.seed)));
    });
    if (related < 0) {
      out.add(shelf);
    } else {
      final prior = out[related];
      final items = [...prior.tracks];
      for (final item in shelf.tracks) {
        if (!items.any((a) => homeItemsMatch(a, item))) items.add(item);
      }
      out[related] = HomeTasteShelf(prior.seed, items.take(10));
    }
  }
  final seen = <MusicItem>[];
  final unique = <HomeTasteShelf>[];
  for (final shelf in out) {
    final tracks = <MusicItem>[];
    for (final item in shelf.tracks) {
      if (seen.any((a) => homeItemsMatch(a, item))) continue;
      seen.add(item);
      tracks.add(item);
      if (tracks.length >= 12) break;
    }
    if (tracks.isNotEmpty) unique.add(HomeTasteShelf(shelf.seed, tracks));
  }
  return unique;
}

List<MusicItem> homeDiscoveryArtists(
  Iterable<HomeTasteShelf> shelves,
  Iterable<MusicItem> known,
) {
  final familiar = known
      .map(
        (item) => item.kind == MusicKind.artist ? norm(item.name) : _lead(item),
      )
      .where((a) => a.isNotEmpty)
      .toSet();
  final found = <String>{};
  final out = <MusicItem>[];
  for (final shelf in shelves) {
    for (final item in shelf.tracks) {
      final page = item.source['recommendation_artist_page'];
      final name = item.artists.firstOrNull;
      if (page is! String ||
          name == null ||
          familiar.contains(norm(name)) ||
          item.source['recommendation_source'] != 'youtube_music_radio' ||
          !item.links.containsKey('YM')) {
        continue;
      }
      try {
        final reference = LibraryReference(MusicKind.artist, 'YM', page);
        if (!found.add(reference.key)) continue;
        out.add(
          MusicItem(
            kind: MusicKind.artist,
            name: name,
            links: {'YM': reference.url},
            source: {
              'artwork': {
                'YM': artworkList(item.source['recommendation_artist_artwork'])
                    .where(
                      (image) =>
                          image['entity_url'] == reference.url &&
                          image['provider'] == 'YM' &&
                          image['role'] == ArtworkRole.artistProfile.name,
                    )
                    .toList(),
              },
            },
          ),
        );
      } on FormatException {
        continue;
      } on ArgumentError {
        continue;
      }
      if (out.length >= 24) return out;
    }
  }
  return out;
}

final homeRecentTracksProvider = Provider<List<MusicItem>>((ref) {
  final policy = ref.watch(providerPolicyControllerProvider);
  return recentHomeTracks(
    ref.watch(listeningHistoryProvider).asData?.value,
    policy,
  );
});

final homeSavedTracksProvider = Provider<List<MusicItem>>((ref) {
  final policy = ref.watch(providerPolicyControllerProvider);
  final library = ref.watch(librarySnapshotProvider).asData?.value;
  return [
    for (final e in library?.entries ?? [])
      if (e.project(policy.enabled, priority: policy.priority) case final item?)
        if (item.kind == MusicKind.track) item,
  ];
});

final homeTastePlanProvider = Provider<HomeTastePlan>((ref) {
  return homeTastePlan(
    ref.watch(listeningHistoryProvider).asData?.value,
    ref.watch(homeSavedTracksProvider),
    ref.watch(providerPolicyControllerProvider),
    DateTime.now(),
  );
});

class _HomeCache {
  final entries = <String, (DateTime, List<MusicItem>)>{};
  List<MusicItem>? get(String key) {
    final record = entries[key];
    if (record == null) return null;
    final ttl = record.$2.isEmpty
        ? const Duration(minutes: 2)
        : const Duration(minutes: 30);
    return DateTime.now().difference(record.$1) < ttl ? record.$2 : null;
  }

  void put(String key, List<MusicItem> items) {
    if (entries.length >= 18 && !entries.containsKey(key)) {
      entries.remove(entries.keys.first);
    }
    entries[key] = (DateTime.now(), List.unmodifiable(items));
  }
}

final _homeFeedCacheProvider = Provider<_HomeCache>((_) => _HomeCache());

/// Keep the feed cache during this app session but cancel any old request
/// when Home is no longer observed or the user's anchor/policy changes.
class HomeFeedSnapshot {
  const HomeFeedSnapshot(this.shelves, {required this.loading});
  final List<HomeTasteShelf> shelves;
  final bool loading;
}

final homeFeedProvider = StreamProvider.autoDispose<HomeFeedSnapshot>((
  ref,
) async* {
  final plan = ref.watch(homeTastePlanProvider);
  final policy = ref.watch(providerPolicyControllerProvider);
  final cache = ref.read(_homeFeedCacheProvider);
  final loader = ref.read(relatedTracksLoaderProvider);
  final recentlyHeard = ref.read(homeRecentTracksProvider);
  var abandoned = false;
  ref.onDispose(() => abandoned = true);
  bool stale() => abandoned || !ref.mounted;
  final shelves = <HomeTasteShelf>[];
  final pending = <(String, MusicItem)>[];
  // Existing data appears immediately while new recommendations refresh.
  for (final seed in plan.seeds) {
    final key =
        '${policy.priority.join(",")}|${(policy.enabled.toList()..sort()).join(",")}|${_lead(seed)}|${norm(seed.name)}|${seed.links.values.join(',')}';
    final cached = cache.get(key);
    if (cached == null) {
      pending.add((key, seed));
    } else {
      shelves.add(HomeTasteShelf(seed, cached));
    }
  }
  List<HomeTasteShelf> visible() => groupHomeShelves(
    shelves.map(
      (shelf) => HomeTasteShelf(
        shelf.seed,
        shelf.tracks.where(
          (item) => !recentlyHeard
              .take(5)
              .any((heard) => homeItemsMatch(item, heard)),
        ),
      ),
    ),
  ).take(4).toList();
  bool alreadyRepresented(MusicItem seed) {
    return shelves.any(
      (shelf) => shelf.tracks.any(
        (track) =>
            _lead(track) == _lead(seed) &&
            track.source['recommendation_source'] == 'youtube_music_radio',
      ),
    );
  }

  yield HomeFeedSnapshot(visible(), loading: pending.isNotEmpty);
  var requests = 0;
  for (final entry in pending) {
    if (stale()) return;
    // Spend the request budget on distinct tastes, not on every artist
    // already discovered in the same provider-corroborated scene.
    if (visible().length >= 4 || requests >= 4) break;
    if (alreadyRepresented(entry.$2)) continue;
    if (requests > 0) {
      await Future<void>.delayed(const Duration(milliseconds: 1100));
    }
    if (stale()) return;
    requests++;
    List<MusicItem> rows = [];
    try {
      rows = await loader(
        entry.$2,
        null,
        policy,
        recentlyHeard.take(5).toList(),
        stale,
      ).timeout(const Duration(seconds: 16));
    } catch (_) {}
    if (stale()) return;
    rows = rows
        .where(
          (m) =>
              !homeItemsMatch(m, entry.$2) &&
              m.links.keys.any(policy.enabled.contains),
        )
        .take(10)
        .toList();
    cache.put(entry.$1, rows);
    shelves.add(HomeTasteShelf(entry.$2, rows));
    yield HomeFeedSnapshot(visible(), loading: true);
  }
  if (!stale()) yield HomeFeedSnapshot(visible(), loading: false);
}, retry: (_, _) => null);

final homeRefreshProvider = Provider<void Function()>((ref) {
  return () {
    ref.invalidate(_homeFeedCacheProvider);
    ref.invalidate(homeFeedProvider);
  };
});

final homeChartProvider = FutureProvider.autoDispose
    .family<MusicChart?, String>((ref, region) async {
      final policy = ref.watch(providerPolicyControllerProvider);
      // Charts have no playback link of their own; still do not query when all
      // online providers are disabled.
      if (policy.enabled.isEmpty) return null;
      final service = ref.read(publicChartsProvider);
      final chart = await service.fetch(region);
      if (!ref.mounted) return null;
      if (chart != null || region == PublicMusicCharts.global) return chart;
      return service.fetch(PublicMusicCharts.global);
    }, retry: (_, _) => null);
