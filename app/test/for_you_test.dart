import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/history/application/listening_history_controller.dart';
import 'package:tunehub_app/features/history/domain/listening_event.dart';
import 'package:tunehub_app/features/history/domain/listening_history_repository.dart';
import 'package:tunehub_app/features/library/application/library_dependencies.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/library/domain/library_repository.dart';
import 'package:tunehub_app/features/recommendations/application/for_you.dart';
import 'package:tunehub_app/features/recommendations/application/related_tracks.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'playback_test.dart' show FakePolicy;

class HistoryFixture extends Fake implements ListeningHistoryRepository {
  HistoryFixture(this.history);
  final ListeningHistory history;
  @override
  Future<ListeningHistory> read() async => history;
}

class LibraryFixture extends Fake implements LibraryRepository {
  LibraryFixture(this.library);
  final LibrarySnapshot library;
  @override
  Future<LibrarySnapshot> read() async => library;
}

void main() {
  test(
    'personalized profile uses local real listening and never sends searches to remote loader',
    () async {
      final ref = LibraryReference(
        MusicKind.track,
        'Y',
        'https://www.youtube.com/watch?v=aaaaaaaaaaa',
      );
      final now = DateTime.now();
      final history = ListeningHistory([
        ListeningEvent(
          id: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          reference: ref,
          title: 'Heard',
          artists: ['Artist'],
          startedAt: now.subtract(const Duration(minutes: 4)),
          lastPlayedAt: now,
          listenedMs: 180000,
        ),
      ]);
      final data = LibrarySnapshot(
        nextId: 3,
        entries: [
          LibraryEntry(
            id: 1,
            reference: LibraryReference(
              MusicKind.track,
              'Y',
              'https://www.youtube.com/watch?v=bbbbbbbbbbb',
            ),
            name: 'Saved related',
            artists: ['Artist'],
            addedAt: now,
          ),
          LibraryEntry(
            id: 2,
            reference: ref,
            name: 'Heard',
            artists: ['Artist'],
            addedAt: now,
          ),
        ],
      );
      final c = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          listeningHistoryRepositoryProvider.overrideWithValue(
            HistoryFixture(history),
          ),
          libraryRepositoryProvider.overrideWithValue(LibraryFixture(data)),
          relatedTracksLoaderProvider.overrideWithValue((
            seed,
            duration,
            policy,
            excluded,
            cancelled,
          ) async {
            expect(seed.name, 'Heard');
            expect(
              duration,
              isNull,
            ); // never use listened duration as full recording duration
            expect(seed.links, {'Y': ref.url});
            return [
              MusicItem(
                kind: MusicKind.track,
                name: 'New related',
                artists: ['Similar artist'],
                links: {'Y': 'https://www.youtube.com/watch?v=ccccccccccc'},
              ),
            ];
          }),
        ],
      );
      addTearDown(c.dispose);
      final items = await c.read(forYouLoaderProvider)([
        'private query',
        'Artist',
      ], () => false);
      expect(items.map((i) => i.name), ['New related', 'Saved related']);
    },
  );
}
