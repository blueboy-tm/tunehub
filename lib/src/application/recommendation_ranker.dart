import '../domain/model.dart';
import '../domain/matching.dart' show norm;

enum RecommendationReason {
  listeningAssociation,
  sharedArtist,
  relatedArtist,
  sharedGenre,
  personalAffinity,
}

class RecommendationCandidate {
  const RecommendationCandidate(this.item, this.reason, this.score);
  final MusicItem item;
  final RecommendationReason reason;
  final double score;
}

/// Artist credits indicate possible musical affinity, not recording identity.
RecommendationCandidate? localArtistRecommendation(
  MusicItem seed,
  MusicItem candidate,
) {
  if (seed.kind != MusicKind.track || candidate.kind != MusicKind.track)
    return null;
  final artists =
      seed.artists.take(1).map(norm).where((s) => s.isNotEmpty).toSet();
  final other =
      candidate.artists.take(1).map(norm).where((s) => s.isNotEmpty).toSet();
  final shared = artists.intersection(other).length;
  if (shared == 0) return null;
  return RecommendationCandidate(
    candidate,
    RecommendationReason.sharedArtist,
    0.3 + 0.15 * shared / artists.union(other).length,
  );
}

/// Ranking is deterministic; the caller supplies exact identity and playback
/// eligibility. Preserve intentional manual duplicate occurrences outside this
/// ranker. Diversity is a soft constraint, never a reason to invent results.
List<RecommendationCandidate> rankRecommendations(
  Iterable<RecommendationCandidate> candidates, {
  required bool Function(MusicItem, MusicItem) sameRecording,
  required bool Function(MusicItem) eligible,
  Iterable<MusicItem> excluded = const [],
  int limit = 5,
  bool strictPrimaryDiversity = false,
}) {
  if (limit <= 0) return const [];
  final sorted =
      candidates
          .where((c) => c.score.isFinite && c.score > 0 && eligible(c.item))
          .toList()
        ..sort((a, b) {
          final score = b.score.compareTo(a.score);
          if (score != 0) return score;
          return _key(a.item).compareTo(_key(b.item));
        });
  final out = <RecommendationCandidate>[];
  final blocked = [...excluded];
  final remaining = <RecommendationCandidate>[];
  for (final c in sorted) {
    if (blocked.any((i) => sameRecording(i, c.item))) continue;
    remaining.add(c);
    blocked.add(c.item);
  }
  final artistCounts = <String, int>{};
  while (out.length < limit && remaining.isNotEmpty) {
    Iterable<String> credits(MusicItem item) =>
        strictPrimaryDiversity
            ? [if (item.artists.isNotEmpty) norm(item.artists.first)]
            : item.artists.map(norm).toSet();
    final index = remaining.indexWhere(
      (c) => credits(c.item).every((a) => (artistCounts[a] ?? 0) < 2),
    );
    if (index < 0 && strictPrimaryDiversity) break;
    final next = remaining.removeAt(index < 0 ? 0 : index);
    out.add(next);
    for (final artist in credits(next.item)) {
      artistCounts[artist] = (artistCounts[artist] ?? 0) + 1;
    }
  }
  return List.unmodifiable(out);
}

String _key(MusicItem item) {
  final links =
      item.links.entries.map((e) => '${e.key}:${e.value}').toList()..sort();
  return links.join('|');
}

/// Search text contributes only weakly and remains on device. A previously
/// heard or followed artist is a stronger signal than a search query.
RecommendationCandidate? personalRecommendation(
  MusicItem item,
  Map<String, double> artistInterests,
  Iterable<String> recentQueries,
) {
  if (item.kind != MusicKind.track) return null;
  var interest = 0.0;
  final artists = item.artists.map(norm).where((a) => a.isNotEmpty).toSet();
  for (final a in artists) {
    interest += artistInterests[a] ?? 0;
  }
  if (interest <= 0) return null;
  final queryMatch = recentQueries
      .map(norm)
      .any(
        (q) => q.isNotEmpty && (artists.contains(q) || q == norm(item.name)),
      );
  return RecommendationCandidate(
    item,
    RecommendationReason.personalAffinity,
    0.8 * interest / (interest + 2) + (queryMatch ? 0.03 : 0),
  );
}
