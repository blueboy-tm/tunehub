import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../../app/dependencies.dart';
import '../../../core/provider_policy/provider_selection.dart';
import '../../library/domain/pasted_track_link.dart';
import '../../playback/application/playback_selection.dart';

typedef CandidateSearch =
    Future<ProviderResult> Function(String query, bool Function() cancelled);

/// Reuse the existing anonymous music search. YouTube video search lacks
/// structured credits; SoundCloud may bootstrap a client ID.
final recommendationCandidateSearchProvider = Provider<CandidateSearch>((ref) {
  var busy = false;
  DateTime? lastStart;
  DateTime? blockedUntil;
  return (query, cancelled) async {
    final now = DateTime.now();
    if (busy ||
        (blockedUntil?.isAfter(now) ?? false) ||
        (lastStart != null &&
            now.difference(lastStart!) < const Duration(seconds: 1))) {
      throw const SearchCancelled();
    }
    final session = ref.read(discoveryProvider);
    final generation = session.policyGeneration;
    final adapter = session
        .engineFor()
        .providers
        .where((p) => p.platform == 'YM')
        .firstOrNull;
    if (cancelled() || adapter is! IdentitySearchProvider) {
      throw const SearchCancelled();
    }
    busy = true;
    lastStart = now;
    try {
      final result = await (adapter as IdentitySearchProvider).searchIdentity(
        MusicKind.track,
        query,
        limit: 8,
      );
      if (result.warnings.isNotEmpty) {
        blockedUntil = DateTime.now().add(const Duration(minutes: 2));
      }
      if (cancelled() || generation != session.policyGeneration) {
        throw const SearchCancelled();
      }
      return result;
    } catch (_) {
      blockedUntil = DateTime.now().add(const Duration(minutes: 2));
      rethrow;
    } finally {
      busy = false;
    }
  };
});

String _exact(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

bool canSearchRecommendation(RelatedRecording row, ProviderSelection policy) =>
    policy.enabled.contains('YM') &&
    row.pages.isEmpty &&
    row.durationMs != null &&
    row.durationMs! > 0 &&
    row.title.trim().isNotEmpty &&
    row.artistCredits.isNotEmpty &&
    row.artistCredits.every((a) => a.trim().isNotEmpty) &&
    row.title.length + row.artistCredits.join(' ').length <= 200 &&
    const {
      RelatedEvidence.recordingAssociation,
      RelatedEvidence.mlhdAssociation,
      RelatedEvidence.artistCatalog,
      RelatedEvidence.appleCatalog,
      RelatedEvidence.verifiedCollaborator,
      RelatedEvidence.sharedArtist,
    }.contains(row.evidence);

/// Return only a unique exact native page. No canonical repository writes.
String? exactRecommendationPage(
  RelatedRecording row,
  ProviderResult result,
  ProviderSelection policy,
) => exactRecommendationHit(row, result, policy)?.url;

Hit? exactRecommendationHit(
  RelatedRecording row,
  ProviderResult result,
  ProviderSelection policy,
) {
  if (!canSearchRecommendation(row, policy) || result.warnings.isNotEmpty) {
    return null;
  }
  final matches = <String, Hit>{};
  for (final hit in result.hits) {
    if (hit.kind != 'tracks' ||
        hit.platform != 'YM' ||
        hit.tentative ||
        _exact(hit.title) != _exact(row.title) ||
        (hit.rawTitle.isNotEmpty &&
            _exact(hit.rawTitle) != _exact(row.title)) ||
        hit.artists.length != row.artistCredits.length ||
        hit.durationMs == null ||
        hit.durationMs! <= 0 ||
        (hit.durationMs! - row.durationMs!).abs() > 2000 ||
        !List.generate(
          hit.artists.length,
          (i) => _exact(hit.artists[i]) == _exact(row.artistCredits[i]),
        ).every((same) => same)) {
      continue;
    }
    final page = parsePastedTrackLink(hit.url);
    if (page == null ||
        page.provider != 'YM' ||
        page.url != hit.url ||
        Uri.parse(page.url).queryParameters['v'] != hit.id ||
        !canPlaySource('YM', page.url, policy.enabled)) {
      return null;
    }
    matches.putIfAbsent(page.url, () => hit);
  }
  if (matches.length == 1) return matches.values.single;
  // Music search can surface the same exact official track as an art-track
  // audio page and an official music video. For audio autoplay, prefer the
  // unique explicit audio page ONLY when the official video has identical
  // provider artist IDs and duration. Do not merge the two identities.
  if (matches.length != 2) return null;
  final audio = matches.entries
      .where((entry) => entry.value.videoType == 'MUSIC_VIDEO_TYPE_ATV')
      .toList();
  final video = matches.values
      .where((hit) => hit.videoType == 'MUSIC_VIDEO_TYPE_OMV')
      .toList();
  if (audio.length != 1 || video.length != 1) return null;
  final a = audio.single.value;
  final v = video.single;
  if (a.durationMs != v.durationMs ||
      !a.artists.every((name) {
        final id = a.artistIds[name];
        final counterpart = v.artists.firstWhere(
          (artist) => _exact(artist) == _exact(name),
          orElse: () => '',
        );
        return id != null && id.isNotEmpty && v.artistIds[counterpart] == id;
      })) {
    return null;
  }
  return a;
}
