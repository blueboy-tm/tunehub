import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/playback/application/music_queue.dart';
import 'package:tunehub_app/features/library/application/library_dependencies.dart';
import 'package:tunehub_app/features/library/domain/library_repository.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/library/domain/local_track_attachment.dart';
import 'package:tunehub_app/features/library/domain/local_track_reference.dart';
import 'package:tunehub_app/features/recommendations/application/related_tracks.dart';
import 'package:tunehub_app/features/recommendations/application/candidate_search.dart';
import 'package:tunehub_app/features/history/domain/listening_event.dart';
import 'package:tunehub_app/features/history/domain/listening_history_repository.dart';
import 'package:tunehub_app/features/history/application/listening_history_controller.dart';

const seedPage = 'https://www.youtube.com/watch?v=aaaaaaaaaaa';
const relatedPage = 'https://www.youtube.com/watch?v=bbbbbbbbbbb';
const localPage =
    'tunehub-local:///aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
MusicItem seed({bool local = false}) => MusicItem(
  kind: MusicKind.track,
  name: 'Seed',
  artists: const ['Artist'],
  links: local ? {localTrackProvider: localPage} : {'Y': seedPage},
);

class FakeRelated implements RelatedRecordingSource {
  FakeRelated(this.items);
  final List<RelatedRecording> items;
  int calls = 0;
  MusicItem? receivedSeed;
  int? receivedDuration;
  @override
  Future<List<RelatedRecording>> related(
    MusicItem seed, {
    required int? durationMs,
    required bool Function() cancelled,
  }) async {
    calls++;
    receivedSeed = seed;
    receivedDuration = durationMs;
    return items;
  }
}

class FixtureLibrary extends Fake implements LibraryRepository {
  FixtureLibrary(this.snapshot);
  final LibrarySnapshot snapshot;
  @override
  Future<LibrarySnapshot> read() async => snapshot;
}

class FixtureHistory extends Fake implements ListeningHistoryRepository {
  FixtureHistory(this.history);
  final ListeningHistory history;
  @override
  Future<ListeningHistory> read() async => history;
}

class FixtureRadioAdapter extends YouTubeMusicProvider {
  int calls = 0;
  bool cancel = false;
  @override
  Future<List<RelatedRecording>> relatedRadio(
    MusicItem seed, {
    required bool Function() cancelled,
  }) async {
    calls++;
    expect(seed.links, {'Y': seedPage});
    cancel = true;
    return [
      RelatedRecording(
        '',
        'Native song',
        'Neighbor',
        0,
        ['https://music.youtube.com/watch?v=bbbbbbbbbbb'],
        evidence: RelatedEvidence.nativeRadio,
        metadataSource: 'youtube_music_radio',
        artistCredits: ['Neighbor'],
        durationMs: 180000,
        artwork: const [
          {'url': 'https://i.ytimg.com/vi/bbbbbbbbbbb/hqdefault.jpg',
           'width': 480, 'height': 360, 'provider': 'YM',
           'entity_url': 'https://music.youtube.com/watch?v=bbbbbbbbbbb',
           'role': 'trackArtwork'},
        ],
      ),
    ];
  }
}

void main() {
  test(
    'native radio reaches queue with provenance, after manual entries, and cancellation discards it',
    () async {
      final adapter = FixtureRadioAdapter();
      final session = Discovery(
        LocalRepository(MemoryIdentityCacheStore()),
        MemoryIdentityCacheStore(),
        [adapter],
      );
      final c = ProviderContainer(
        overrides: [discoveryProvider.overrideWithValue(session)],
      );
      addTearDown(session.dispose);
      addTearDown(c.dispose);
      final loader = c.read(relatedTracksLoaderProvider);
      final policy = ProviderSelection();
      final rows = await loader(seed(), 180000, policy, [], () => false);
      expect(
        rows.single.source['recommendation_source'],
        'youtube_music_radio',
      );
      expect(rows.single.source['recommendation_mbid'], isNull);
      final queue = c.read(musicQueueProvider.notifier);
      queue.start([seed()], 0, radio: true);
      queue.add(
        MusicItem(
          kind: MusicKind.track,
          name: 'Manual',
          artists: ['Other'],
          links: {'Y': 'https://www.youtube.com/watch?v=ccccccccccc'},
        ),
      );
      final state = c.read(musicQueueProvider);
      queue.appendRecommended(
        rows,
        epoch: state.autoplayEpoch,
        currentId: state.current!.id,
      );
      expect(c.read(musicQueueProvider).upcoming.map((e) => e.item.name), [
        'Manual',
        'Native song',
      ]);
      final queued = c.read(musicQueueProvider).upcoming.last.item;
      final projected = session.projectItem(queued)!;
      final artwork = selectArtwork(projected, policy.priority, policy.enabled,
          44, ArtworkContext.thumbnail);
      expect(artwork.first['entity_url'], queued.links['YM']);
      expect(artworkList((queued.source['artwork'] as Map)['YM']).single['width'], 480);
      adapter.cancel = false;
      expect(
        await loader(seed(), 180000, policy, [], () => adapter.cancel),
        isEmpty,
      );
      expect(adapter.calls, 2);
      expect(
        await loader(seed(local: true), 180000, policy, [], () => false),
        isEmpty,
      );
      expect(adapter.calls, 2);
    },
  );

  test(
    'missing page handoff admits only a unique exact public track',
    () async {
      for (final scenario in [
        'exact',
        'title',
        'artist',
        'duration',
        'unknown',
        'ambiguous',
        'offline',
        'cancelled',
        'genre',
      ]) {
        var cancelled = false;
        var calls = 0;
        const page = 'https://music.youtube.com/watch?v=bbbbbbbbbbb';
        final remote = FakeRelated([
          RelatedRecording(
            'fixture',
            'Related',
            'Other',
            0,
            [],
            artistCredits: ['Other', 'Guest'],
            durationMs: 180000,
            evidence: scenario == 'genre'
                ? RelatedEvidence.genreRadio
                : RelatedEvidence.recordingAssociation,
          ),
        ]);
        Hit hit(String id, String url) => Hit(
          kind: 'tracks',
          platform: 'YM',
          id: id,
          url: url,
          title: scenario == 'title' ? 'Related remix' : 'Related',
          artists: scenario == 'artist'
              ? ['Guest', 'Other']
              : ['Other', 'Guest'],
          durationMs: scenario == 'unknown'
              ? null
              : scenario == 'duration'
              ? 183000
              : 181000,
        );
        final c = ProviderContainer(
          overrides: [
            keylessRelatedSourceProvider.overrideWithValue(remote),
            recommendationCandidateSearchProvider.overrideWithValue((
              query,
              stale,
            ) async {
              calls++;
              expect(query, 'Related Other Guest');
              if (scenario == 'cancelled') cancelled = true;
              return ProviderResult([
                hit('bbbbbbbbbbb', page),
                if (scenario == 'ambiguous')
                  hit(
                    'ccccccccccc',
                    'https://music.youtube.com/watch?v=ccccccccccc',
                  ),
              ]);
            }),
          ],
        );
        try {
          final result = await c.read(relatedTracksLoaderProvider)(
            seed(),
            180000,
            ProviderSelection(active: scenario == 'offline' ? [] : ['Y', 'YM']),
            [],
            () => cancelled,
          );
          if (scenario == 'exact') {
            expect(result.single.links, {'YM': page});
            expect(
              result.single.source['recommendation_page_source'],
              'exact_search',
            );
            expect(
              result.single.source.containsKey('recommendation_mbid'),
              isFalse,
            );
          } else {
            expect(result, isEmpty, reason: scenario);
          }
          expect(calls, ['offline', 'genre'].contains(scenario) ? 0 : 1);
        } finally {
          c.dispose();
        }
      }
    },
  );

  test('official audio/video counterparts select the unique audio page', () {
    final row = RelatedRecording(
      'fixture',
      'Darvish',
      'Artist',
      0,
      [],
      artistCredits: ['Artist'],
      durationMs: 257578,
      evidence: RelatedEvidence.sharedArtist,
    );
    final policy = ProviderSelection(active: ['YM']);
    Hit hit(String id, String type, String artistId, int duration) => Hit(
      kind: 'tracks',
      platform: 'YM',
      id: id,
      url: 'https://music.youtube.com/watch?v=$id',
      title: 'Darvish',
      rawTitle: 'Darvish',
      artists: ['Artist'],
      artistIds: {'Artist': artistId},
      durationMs: duration,
      videoType: type,
    );
    final audio = hit(
      'bbbbbbbbbbb',
      'MUSIC_VIDEO_TYPE_ATV',
      'artist_id',
      258000,
    );
    final video = hit(
      'ccccccccccc',
      'MUSIC_VIDEO_TYPE_OMV',
      'artist_id',
      258000,
    );
    expect(
      exactRecommendationPage(row, ProviderResult([audio, video]), policy),
      audio.url,
    );
    for (final other in [
      hit('ccccccccccc', 'MUSIC_VIDEO_TYPE_ATV', 'artist_id', 258000),
      hit('ccccccccccc', 'MUSIC_VIDEO_TYPE_OMV', 'other_artist_id', 258000),
      hit('ccccccccccc', 'MUSIC_VIDEO_TYPE_OMV', 'artist_id', 259000),
      hit('ccccccccccc', 'MUSIC_VIDEO_TYPE_OMV', '', 258000),
    ]) {
      expect(
        exactRecommendationPage(row, ProviderResult([audio, other]), policy),
        isNull,
      );
    }
  });

  test(
    'repeated qualified adjacent listens are local association evidence',
    () async {
      final now = DateTime.now().toUtc();
      ListeningEvent event(
        int id,
        String title,
        String artist,
        String page,
        DateTime started,
        int listenedMs,
      ) => ListeningEvent(
        id: id.toRadixString(16).padLeft(32, '0'),
        reference: LibraryReference(MusicKind.track, 'Y', page),
        title: title,
        artists: [artist],
        startedAt: started,
        lastPlayedAt: started.add(Duration(milliseconds: listenedMs)),
        listenedMs: listenedMs,
      );
      final history = ListeningHistory([
        for (var i = 1; i <= 2; i++) ...[
          event(
            i * 10,
            'Seed',
            'Artist',
            seedPage,
            now.subtract(Duration(days: i)),
            60000,
          ),
          event(
            i * 10 + 1,
            'Related',
            'Other',
            relatedPage,
            now.subtract(Duration(days: i)).add(const Duration(minutes: 2)),
            60000,
          ),
        ],
        event(
          30,
          'Seed',
          'Artist',
          seedPage,
          now.subtract(const Duration(days: 3)),
          60000,
        ),
        event(
          31,
          'Short',
          'Weak',
          'https://www.youtube.com/watch?v=ccccccccccc',
          now.subtract(const Duration(days: 3)).add(const Duration(minutes: 2)),
          10000,
        ),
      ]);
      final remote = FakeRelated([]);
      final c = ProviderContainer(
        overrides: [
          keylessRelatedSourceProvider.overrideWithValue(remote),
          listeningHistoryRepositoryProvider.overrideWithValue(
            FixtureHistory(history),
          ),
        ],
      );
      addTearDown(c.dispose);
      final result = await c.read(relatedTracksLoaderProvider)(
        seed(),
        180000,
        ProviderSelection(active: ['Y']),
        [],
        () => false,
      );
      expect(result.single.name, 'Related');
      expect(
        result.single.source['recommendation_evidence'],
        'localListeningSequence',
      );
      expect(remote.receivedSeed!.source.containsKey('history'), isFalse);
      expect(remote.receivedSeed!.name, 'Seed');
      expect(remote.receivedSeed!.artists, ['Artist']);
    },
  );

  test(
    'public exact link selected, disabled and invalid links are excluded',
    () async {
      final remote = FakeRelated([
        RelatedRecording('a', 'Related', 'Other artist', 0, [
          relatedPage,
          'https://evil.test/track',
        ]),
        RelatedRecording('b', 'Disabled', 'Artist', 1, [
          'https://soundcloud.com/fixture/track',
        ]),
        RelatedRecording('c', 'Invalid', 'Artist', 2, [
          'https://open.spotify.com/artist/abcdefghijklmnopqrstuv',
        ]),
      ]);
      final c = ProviderContainer(
        overrides: [keylessRelatedSourceProvider.overrideWithValue(remote)],
      );
      addTearDown(c.dispose);
      final load = c.read(relatedTracksLoaderProvider);
      final result = await load(
        seed(),
        180000,
        ProviderSelection(active: ['Y']),
        [],
        () => false,
      );
      expect(result.single.name, 'Related');
      expect(result.single.links, {'Y': relatedPage});
      expect(remote.calls, 1);
    },
  );
  test('radio excludes genre and unverified artist associations', () async {
    final remote = FakeRelated([
      RelatedRecording('genre', 'Genre', 'Other', 0, [
        'https://www.youtube.com/watch?v=ccccccccccc',
      ], evidence: RelatedEvidence.genreRadio),
      RelatedRecording('artist', 'Radio', 'Similar', 1, [
        'https://www.youtube.com/watch?v=ddddddddddd',
      ], evidence: RelatedEvidence.artistRadio),
      RelatedRecording('recording', 'Associated', 'Artist', 2, [relatedPage]),
    ]);
    final c = ProviderContainer(
      overrides: [keylessRelatedSourceProvider.overrideWithValue(remote)],
    );
    addTearDown(c.dispose);
    final rows = await c.read(relatedTracksLoaderProvider)(
      seed(),
      180000,
      ProviderSelection(active: ['Y']),
      [],
      () => false,
    );
    expect(rows.map((row) => row.name), ['Associated']);
    expect(rows.map((row) => row.source['recommendation_evidence']), [
      'recordingAssociation',
    ]);
  });

  test(
    'attached Library YM seed without public duration requests remote',
    () async {
      final remote = FakeRelated([
        RelatedRecording('fixture', 'Related', 'Other', 0, [relatedPage]),
      ]);
      final reference = LibraryReference(
        MusicKind.track,
        'YM',
        'https://music.youtube.com/watch?v=aaaaaaaaaaa',
      );
      final entry = LibraryEntry(
        id: 1,
        reference: reference,
        name: 'Seed',
        artists: const ['Artist'],
        addedAt: DateTime.utc(2026),
      );
      final policy = ProviderSelection();
      final attached = projectAttachedEntry(
        entry,
        policy.enabled,
        policy.priority,
        {reference.key: localPage},
      )!;
      expect(attached.links[localTrackProvider], localPage);
      expect(attached.source['duration_ms'], isNull);
      final c = ProviderContainer(
        overrides: [keylessRelatedSourceProvider.overrideWithValue(remote)],
      );
      addTearDown(c.dispose);
      final rows = await c.read(relatedTracksLoaderProvider)(
        attached,
        180000,
        policy,
        [],
        () => false,
      );
      expect(remote.calls, 1);
      expect(remote.receivedSeed!.links, {'YM': reference.url});
      expect(
        remote.receivedSeed!.source.containsKey('local_attachment_anchor'),
        isFalse,
      );
      expect(remote.receivedDuration, isNull);
      expect(rows.single.links, {'Y': relatedPage});
    },
  );

  test('local-only private title never leaves device', () async {
    final remote = FakeRelated([]);
    final c = ProviderContainer(
      overrides: [keylessRelatedSourceProvider.overrideWithValue(remote)],
    );
    addTearDown(c.dispose);
    expect(
      await c.read(relatedTracksLoaderProvider)(
        seed(local: true),
        180000,
        ProviderSelection(),
        [],
        () => false,
      ),
      isEmpty,
    );
    expect(remote.calls, 0);
  });
  test('saved same-artist tracks survive empty remote result', () async {
    final remote = FakeRelated([]);
    final snapshot = LibrarySnapshot(
      nextId: 3,
      entries: [
        LibraryEntry(
          id: 1,
          reference: LibraryReference(MusicKind.track, 'Y', relatedPage),
          name: 'Saved track',
          artists: const ['Artist'],
          addedAt: DateTime.utc(2026),
        ),
        LibraryEntry(
          id: 2,
          reference: LibraryReference(
            MusicKind.track,
            'Y',
            'https://www.youtube.com/watch?v=ccccccccccc',
          ),
          name: 'Unrelated',
          artists: const ['Another'],
          addedAt: DateTime.utc(2026),
        ),
      ],
    );
    final c = ProviderContainer(
      overrides: [
        keylessRelatedSourceProvider.overrideWithValue(remote),
        libraryRepositoryProvider.overrideWithValue(FixtureLibrary(snapshot)),
      ],
    );
    addTearDown(c.dispose);
    final result = await c.read(relatedTracksLoaderProvider)(
      seed(),
      180000,
      ProviderSelection(active: ['Y']),
      [],
      () => false,
    );
    expect(result.single.name, 'Saved track');
  });
}
