import 'dart:collection';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../../app/dependencies.dart';
import '../../../core/diagnostics/debug_diagnostics.dart';
import '../../../core/provider_policy/provider_selection.dart';
import '../../../core/provider_policy/provider_policy.dart';
import '../../history/application/listening_history_controller.dart';
import '../../library/application/local_track_attachments.dart';
import '../../library/application/local_track_provider.dart';
import '../../library/application/playlists_controller.dart';
import '../../library/application/library_dependencies.dart';
import '../../library/domain/local_track_attachment.dart';
import '../../library/domain/library_entry.dart';
import '../../library/domain/personal_playlist.dart';
import '../../history/domain/listening_event.dart';
import '../../library/domain/local_track_reference.dart';
import '../../library/domain/pasted_track_link.dart';
import '../../playback/application/playback_selection.dart';
import 'candidate_search.dart';

typedef RelatedTracksLoader =
    Future<List<MusicItem>> Function(
      MusicItem seed,
      int? durationMs,
      ProviderSelection policy,
      List<MusicItem> excluded,
      bool Function() cancelled,
    );

/// Retains the legacy list loader contract while carrying remote availability.
class RelatedTracksResult extends UnmodifiableListView<MusicItem> {
  RelatedTracksResult(super.source, {required this.status});
  final RelatedRecordingStatus status;
}

final keylessRelatedSourceProvider = Provider<RelatedRecordingSource>(
  (_) => KeylessRelatedRecordings(),
);

/// Offline-first, bounded, independent of the Search UI state.
final relatedTracksLoaderProvider = Provider<RelatedTracksLoader>((ref) {
  return (seed, duration, policy, excluded, cancelled) async {
    Future<T?> bounded<T>(Future<T?> future) async {
      try {
        return await future.timeout(const Duration(seconds: 2));
      } catch (error) {
        recommendationTrace(
          'loader.local_read_error',
          () => 'type=${error.runtimeType}',
        );
        return null;
      }
    }

    final libraryFuture = bounded<LibrarySnapshot>(
      ref.read(libraryRepositoryProvider)?.read() ?? Future.value(null),
    );
    final playlistFuture = bounded<PlaylistSnapshot>(
      ref.read(playlistRepositoryProvider)?.read() ?? Future.value(null),
    );
    final historyFuture = bounded<ListeningHistory>(
      ref.read(listeningHistoryRepositoryProvider)?.read() ??
          Future.value(null),
    );
    final library = await libraryFuture;
    final playlists = await playlistFuture;
    final history = await historyFuture;
    final attachments =
        ref.read(localTrackAttachmentsProvider).asData?.value ??
        const <String, String>{};
    if (cancelled()) {
      recommendationTrace('loader.cancelled', () => 'before_pool=true');
      return const [];
    }
    final entries = [
      ...?library?.entries,
      for (final playlist in playlists?.playlists ?? [])
        ...playlist.tracks.map((slot) => slot.entry),
    ];
    final pool = <MusicItem>[
      for (final entry in entries)
        if (projectAttachedEntry(
              entry,
              policy.enabled,
              policy.priority,
              attachments,
            )
            case final MusicItem item)
          item,
      for (final event in history?.events ?? [])
        if (event.project(policy.enabled) case final MusicItem item) item,
    ];
    final sequence = [...?history?.events]
      ..sort((a, b) => a.startedAt.compareTo(b.startedAt));
    final associations = <String, Set<String>>{};
    final now = DateTime.now().toUtc();
    for (var i = 0; i + 1 < sequence.length; i++) {
      final before = sequence[i], after = sequence[i + 1];
      final first = before.project(policy.enabled);
      final next = after.project(policy.enabled);
      final gap = after.startedAt.difference(before.lastPlayedAt);
      if (first == null ||
          next == null ||
          before.listenedMs < 30000 ||
          after.listenedMs < 30000 ||
          now.difference(after.lastPlayedAt) > const Duration(days: 60) ||
          gap.isNegative ||
          gap > const Duration(minutes: 30)) {
        continue;
      }
      if (sharesPlaybackIdentity(seed, first) &&
          !sharesPlaybackIdentity(seed, next)) {
        (associations[after.reference.key] ??= {}).add(
          before.startedAt.toIso8601String().substring(0, 10),
        );
      }
    }
    final associated = <MusicItem>[
      for (final e in sequence)
        if ((associations[e.reference.key]?.length ?? 0) >= 2)
          ?e.project(policy.enabled),
    ];
    final local = <RecommendationCandidate>[];
    final localOnly =
        seed.links.containsKey(localTrackProvider) &&
        !seed.links.keys.any(policy.enabled.contains);
    for (final item in [...associated, ...pool].take(500)) {
      if (cancelled()) return const [];
      final sequential = associated.any((a) => sharesPlaybackIdentity(a, item));
      final candidate = sequential
          ? RecommendationCandidate(
              item,
              RecommendationReason.listeningAssociation,
              .72,
            )
          : localArtistRecommendation(seed, item);
      if (candidate != null) {
        final source = selectPlaybackSource(item, policy);
        if (source == null ||
            localOnly && source.provider != localTrackProvider) {
          continue;
        }
        if (source.provider == localTrackProvider) {
          try {
            final store = await ref.read(localTrackStoreProvider.future);
            if (cancelled() || await store.mediaFor(source.url) == null) {
              continue;
            }
          } catch (_) {
            continue;
          }
        }
        local.add(
          RecommendationCandidate(
            MusicItem(
              kind: item.kind,
              name: item.name,
              artists: item.artists,
              links: item.links,
              matchStatus: item.matchStatus,
              source: {
                ...item.source,
                'recommendation_evidence': sequential
                    ? 'localListeningSequence'
                    : 'localLibraryHistory',
              },
            ),
            candidate.reason,
            candidate.score,
          ),
        );
      }
    }
    final watch = Stopwatch()..start();
    bool expired() =>
        cancelled() || watch.elapsed > const Duration(seconds: 14);
    final remote = <RecommendationCandidate>[];
    var remoteStatus = RelatedRecordingStatus.available;
    recommendationTrace(
      'loader.seed_gate',
      () =>
          'local_only=$localOnly local_attached=${seed.links.containsKey(localTrackProvider)} '
          'candidate=${seed.source['candidate'] == true} '
          'possible=${seed.matchStatus?.startsWith('possible') ?? false} '
          'enabled_count=${policy.enabled.length} playback_enabled=${policy.enabled.any(const {'Y', 'YM', 'SC'}.contains)} '
          'anchors=${attachmentAnchors(seed).length} local_candidates=${local.length} '
          'excluded=${excluded.length} cancelled=${cancelled()}',
    );
    // Never send the private local-only track metadata outside the device.
    if (!localOnly &&
        seed.source['candidate'] != true &&
        !(seed.matchStatus?.startsWith('possible') ?? false) &&
        policy.enabled.any(const {'Y', 'YM', 'SC'}.contains) &&
        !cancelled()) {
      final source = ref.read(keylessRelatedSourceProvider);
      try {
        final publicSeed = MusicItem(
          kind: MusicKind.track,
          name: seed.name,
          artists: seed.artists,
          links: {
            for (final e in seed.links.entries)
              if (policy.enabled.contains(e.key) &&
                  attachmentAnchors(seed).any((a) => a.provider == e.key))
                if (parsePastedTrackLink(e.value) case final page?)
                  if (page.provider == e.key) page.provider: page.url,
          },
          source: {
            'recommendation_allowed_providers': policy.enabled.toList(),
            if (seed.source['isrc'] is String) 'isrc': seed.source['isrc'],
            if (const {
              'listenbrainz',
              'musicbrainz',
            }.contains(seed.source['recommendation_source'])) ...{
              'recommendation_source': seed.source['recommendation_source'],
              'recommendation_mbid': seed.source['recommendation_mbid'],
            },
          },
        );
        final publicDuration = seed.links.containsKey(localTrackProvider)
            ? (seed.source['duration_ms'] is int
                  ? seed.source['duration_ms'] as int
                  : null)
            : duration;
        recommendationTrace(
          'loader.public_seed',
          () =>
              'links=${publicSeed.links.length} ym=${publicSeed.links.containsKey('YM')} '
              'duration_known=${publicDuration != null && publicDuration > 0} '
              'request=${publicSeed.links.isNotEmpty}',
        );
        final List<RelatedRecording> rows;
        if (publicSeed.links.isEmpty) {
          rows = const [];
        } else if (source is KeylessRelatedRecordings) {
          final session = ref.read(discoveryProvider);
          final generation = session.policyGeneration;
          bool stale() => expired() || generation != session.policyGeneration;
          final adapter = policy.enabled.contains('YM')
              ? session
                    .engineFor()
                    .providers
                    .whereType<PolicyProvider>()
                    .where((provider) => provider.platform == 'YM')
                    .firstOrNull
              : null;
          final native = adapter == null
              ? <RelatedRecording>[]
              : await adapter.relatedRadio(publicSeed, cancelled: stale);
          if (cancelled() || generation != session.policyGeneration) {
            return const [];
          }
          if (native.isNotEmpty) {
            rows = native;
          } else {
            final result = await source
                .relatedWithStatus(
                  publicSeed,
                  durationMs: publicDuration,
                  cancelled: stale,
                )
                .timeout(const Duration(seconds: 15));
            if (cancelled() || generation != session.policyGeneration) {
              return const [];
            }
            rows = result.rows;
            remoteStatus = result.status;
          }
        } else {
          rows = await source
              .related(
                publicSeed,
                durationMs: publicDuration,
                cancelled: expired,
              )
              .timeout(const Duration(seconds: 15));
        }
        recommendationTrace(
          'loader.remote_rows',
          () =>
              'rows=${rows.length} expired=${expired()} elapsed_ms=${watch.elapsedMilliseconds}',
        );
        if (!expired()) {
          var searchBudget = 1;
          for (final row in rows) {
            if (expired()) break;
            if (row.evidence == RelatedEvidence.genreRadio ||
                row.evidence == RelatedEvidence.artistRadio) {
              continue;
            }
            Hit? searchedHit;
            String? searchedPage;
            if (searchBudget > 0 && canSearchRecommendation(row, policy)) {
              searchBudget--;
              try {
                final result = await ref
                    .read(recommendationCandidateSearchProvider)(
                      [row.title, ...row.artistCredits].join(' '),
                      expired,
                    )
                    .timeout(const Duration(seconds: 2));
                if (expired()) break;
                searchedHit = exactRecommendationHit(row, result, policy);
                searchedPage = searchedHit?.url;
                if (result.warnings.isNotEmpty) {
                  remoteStatus = RelatedRecordingStatus.unavailable;
                  searchBudget = 0;
                }
              } catch (_) {
                remoteStatus = RelatedRecordingStatus.unavailable;
                searchBudget = 0;
              }
            }
            final pages = [
              ...row.pages,
              ?searchedPage,
            ].map(parsePastedTrackLink).nonNulls.toSet().toList();
            // Use one explicit recording URL only, not a speculative cross-
            // provider identity merge. Playback discovery may independently
            // corroborate additional sources later.
            for (final provider in [
              ...policy.priority.where((p) => p != 'Spotify'),
              'Spotify',
            ]) {
              final links = pages
                  .where(
                    (p) =>
                        p.provider == provider &&
                        (canPlaySource(provider, p.url, policy.enabled) ||
                            provider == 'Spotify' &&
                                policy.enabled.contains(provider) &&
                                policy.enabled.any(
                                  const {'Y', 'YM', 'SC'}.contains,
                                )),
                  )
                  .map((p) => p.url)
                  .toSet();
              if (links.length != 1) continue;
              final artwork = row.artwork.where((image) =>
                  image['provider'] == provider &&
                  image['entity_url'] == links.single).toList();
              remote.add(
                RecommendationCandidate(
                  MusicItem(
                    kind: MusicKind.track,
                    name: row.title,
                    artists: row.artistCredits.isEmpty
                        ? [row.artist]
                        : row.artistCredits,
                    links: {provider: links.single},
                    source: {
                      if (artwork.isNotEmpty)
                        'artwork': {provider: artwork}
                      else if (searchedHit != null && searchedHit.url == links.single &&
                          searchedHit.artwork.isNotEmpty)
                        'artwork': {provider: observedArtwork(searchedHit)},
                      'recommendation_source': switch (row.metadataSource) {
                        'musicbrainz' => 'musicbrainz',
                        'apple_catalog' => 'apple_catalog',
                        'youtube_music_radio' => 'youtube_music_radio',
                        _ => 'listenbrainz',
                      },
                      if (row.mbid.isNotEmpty && searchedPage == null)
                        'recommendation_mbid': row.mbid,
                      if (row.durationMs != null) 'duration_ms': row.durationMs,
                      if (searchedPage != null)
                        'recommendation_page_source': 'exact_search',
                      if (row.primaryArtistId != null)
                        'recommendation_primary_artist_mbid':
                            row.primaryArtistId,
                      if (provider == 'YM' &&
                          row.metadataSource == 'youtube_music_radio' &&
                          row.nativeArtistPage != null)
                        'recommendation_artist_page': row.nativeArtistPage,
                      if (provider == 'YM' && row.nativeArtistArtwork.isNotEmpty)
                        'recommendation_artist_artwork': row.nativeArtistArtwork,
                      'recommendation_evidence': row.evidence.name,
                      'recommendation_metadata_source': row.metadataSource,
                    },
                  ),
                  switch (row.evidence) {
                    RelatedEvidence.recordingAssociation ||
                    RelatedEvidence.mlhdAssociation =>
                      RecommendationReason.listeningAssociation,
                    RelatedEvidence.nativeRadio ||
                    RelatedEvidence.artistRadio ||
                    RelatedEvidence.verifiedCollaborator =>
                      RecommendationReason.relatedArtist,
                    RelatedEvidence.appleCatalog ||
                    RelatedEvidence.artistCatalog ||
                    RelatedEvidence.sharedArtist =>
                      RecommendationReason.sharedArtist,
                    RelatedEvidence.genreRadio =>
                      RecommendationReason.sharedGenre,
                  },
                  (switch (row.evidence) {
                        RelatedEvidence.nativeRadio => 1.0,
                        RelatedEvidence.recordingAssociation ||
                        RelatedEvidence.mlhdAssociation => .9,
                        RelatedEvidence.artistRadio ||
                        RelatedEvidence.verifiedCollaborator => .65,
                        RelatedEvidence.appleCatalog ||
                        RelatedEvidence.artistCatalog ||
                        RelatedEvidence.sharedArtist => .78,
                        RelatedEvidence.genreRadio => .25,
                      }) /
                      (1 + row.rank * .1),
                ),
              );
              break;
            }
          }
        }
      } catch (error) {
        remoteStatus = RelatedRecordingStatus.unavailable;
        recommendationTrace(
          'loader.remote_error',
          () =>
              'type=${error.runtimeType} elapsed_ms=${watch.elapsedMilliseconds}',
        );
      }
    }
    if (cancelled()) {
      recommendationTrace('loader.cancelled', () => 'before_rank=true');
      return const [];
    }
    var rejected = 0;
    var duplicate = 0;
    final ranked = rankRecommendations(
      [...remote, ...local],
      strictPrimaryDiversity: true,
      sameRecording: (a, b) {
        final same =
            sharesPlaybackIdentity(a, b) ||
            (a.artists.isNotEmpty &&
                b.artists.isNotEmpty &&
                norm(a.name) == norm(b.name) &&
                norm(a.artists.first) == norm(b.artists.first)) ||
            (const {
                  'listenbrainz',
                  'musicbrainz',
                }.contains(a.source['recommendation_source']) &&
                const {
                  'listenbrainz',
                  'musicbrainz',
                }.contains(b.source['recommendation_source']) &&
                a.source['recommendation_mbid'] != null &&
                a.source['recommendation_mbid'] ==
                    b.source['recommendation_mbid']);
        if (same) duplicate++;
        return same;
      },
      eligible: (item) {
        final eligible =
            item.source['candidate'] != true &&
            !(item.matchStatus?.startsWith('possible') ?? false) &&
            (selectPlaybackSource(item, policy) != null ||
                canDiscoverPlayback(item, policy));
        if (!eligible) rejected++;
        return eligible;
      },
      excluded: [seed, ...excluded],
    ).map((r) => r.item).toList(growable: false);
    recommendationTrace(
      'loader.admission',
      () =>
          'remote=${remote.length} local=${local.length} ineligible=$rejected '
          'duplicate_or_excluded=$duplicate admitted=${ranked.length}',
    );
    return RelatedTracksResult(ranked, status: remoteStatus);
  };
});
