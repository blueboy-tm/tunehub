import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/library/application/local_track_attachments.dart';
import 'package:tunehub_app/features/library/application/local_track_provider.dart';
import 'package:tunehub_app/features/library/data/file_library_repository.dart';
import 'package:tunehub_app/features/library/data/file_playlist_repository.dart';
import 'package:tunehub_app/features/library/data/local_track_store.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/library/domain/local_track_attachment.dart';
import 'package:tunehub_app/features/library/domain/local_track_reference.dart';
import 'package:tunehub_app/features/media_extraction/domain/extracted_media.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/application/playback_discovery.dart';
import 'package:tunehub_app/features/playback/application/playback_selection.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_core/tunehub_core.dart';

import 'playback_test.dart' show FakeBackend;

const _page = 'https://soundcloud.com/fixture/exact';
const _sameNamePage = 'https://soundcloud.com/fixture/other';
const _spotify = 'https://open.spotify.com/track/0123456789abcdefghijkl';

class _Offline extends ProviderPolicyController {
  @override
  ProviderSelection build() => ProviderSelection(active: const []);
}

MusicItem _online(String page, {bool candidate = false}) => MusicItem(
  kind: MusicKind.track,
  name: 'Same title',
  artists: const ['Artist'],
  links: {'SC': page},
  source: {if (candidate) 'candidate': true},
);

class _MemoryAttachments extends LocalTrackAttachmentController {
  _MemoryAttachments(this.attachments);
  final TrackAttachments attachments;
  @override
  Future<TrackAttachments> build() async => attachments;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the same saved online track plays its attached copy after offline restart',
    () async {
      final dir = await Directory.systemTemp.createTemp('attached-track-');
      addTearDown(() => dir.delete(recursive: true));
      final root = Directory('${dir.path}/local-audio');
      final store = LocalTrackStore(root);
      final original = await File(
        'test/fixtures/local_tagged_audio.mp3',
      ).copy('${dir.path}/picked.mp3');
      final draft = await store.prepare(XFile(original.path));
      await store.commit(draft);
      await draft.dispose();
      final local = draft.item.links[localTrackProvider]!;
      final anchor = LibraryReference(MusicKind.track, 'SC', _page);

      final library = FileLibraryRepository(
        File('${dir.path}/personal-library.json'),
      );
      final playlist = FilePlaylistRepository(
        File('${dir.path}/personal-playlists.json'),
      );
      final saved = await library.save(_online(_page), 'SC', enabled: {'SC'});
      final playlistId = await playlist.create('Offline fixture');
      await playlist.addTrack(
        playlistId,
        _online(_page),
        anchor,
        enabled: {'SC'},
      );

      final before = ProviderContainer(
        overrides: [localTrackStoreProvider.overrideWith((ref) async => store)],
      );
      await before
          .read(localTrackAttachmentsProvider.notifier)
          .attach(anchor, local);
      before.dispose();
      await original.delete();

      final backend = FakeBackend();
      final reopened = LocalTrackStore(root);
      final after = ProviderContainer(
        overrides: [
          localTrackStoreProvider.overrideWith((ref) async => reopened),
          providerPolicyControllerProvider.overrideWith(_Offline.new),
          playbackBackendFactoryProvider.overrideWithValue(() => backend),
          playbackDiscoveryEntryProvider.overrideWithValue((_) {
            fail('Local playback must not start online discovery');
          }),
        ],
      );
      addTearDown(after.dispose);
      final attachments = await after.read(
        localTrackAttachmentsProvider.future,
      );
      final entries = (await library.read()).entries;
      expect(entries, hasLength(1));
      expect(entries.single.id, saved.id);
      expect(entries.single.reference.key, anchor.key);
      final row = projectAttachedEntry(entries.single, {}, [], attachments)!;
      expect(row.links, {'SC': _page, localTrackProvider: local});
      final playlistEntry = (await playlist.read())
          .find(playlistId)!
          .tracks
          .single
          .entry;
      expect(
        projectAttachedEntry(playlistEntry, {}, [], attachments)?.links,
        row.links,
      );
      final onlineOptions = verifiedPlaybackSources(
        row,
        ProviderSelection(active: ['SC']),
      );
      expect(onlineOptions.map((s) => s.provider), [localTrackProvider, 'SC']);

      final playback = after.read(playbackControllerProvider.notifier);
      await playback.playTrack(row);
      expect(
        after.read(playbackControllerProvider).request?.source.provider,
        localTrackProvider,
      );
      expect(
        after.read(playbackControllerProvider).phase,
        PlaybackPhase.active,
      );
      expect(backend.opens, 1);
      await playback.stop();

      await after.read(localTrackAttachmentsProvider.notifier).detach(anchor);
      final next = after.read(localTrackAttachmentsProvider).requireValue;
      expect(
        projectAttachedEntry(entries.single, {'SC'}, ['SC'], next)?.links,
        {'SC': _page},
      );
      expect(await reopened.mediaFor(local), isNotNull);
      expect((await library.read()).entries.single.id, saved.id);
    },
  );

  test(
    'attachments use exact or previously verified references, not equal titles',
    () {
      final local = 'tunehub-local:///${List.filled(64, '1').join()}';
      final anchor = LibraryReference(MusicKind.track, 'SC', _page);
      final spotify = LibraryReference(MusicKind.track, 'Spotify', _spotify);
      final attachments = {anchor.key: local};
      final other = _online(_sameNamePage);
      expect(withAttachedAudio(other, attachments).links, other.links);
      final possible = _online(_page, candidate: true);
      expect(withAttachedAudio(possible, attachments).links, possible.links);
      final saved = LibraryEntry(
        id: 1,
        reference: spotify,
        name: 'Same title',
        artists: const ['Artist'],
        addedAt: DateTime.utc(2026),
        identity: LibraryIdentity([
          LibraryIdentityMember(anchor, '123', 'selected_page'),
          LibraryIdentityMember(
            spotify,
            '0123456789abcdefghijkl',
            'recording_isrc',
          ),
        ]),
      );
      final projected = projectAttachedEntry(saved, {}, [], attachments)!;
      expect(projected.links[localTrackProvider], local);
      expect(projected.links['Spotify'], _spotify);
      final unrelated = MusicItem(
        kind: other.kind,
        name: other.name,
        links: {...other.links, localTrackProvider: local},
      );
      expect(
        samePlaybackRecording(projected, unrelated, ProviderSelection()),
        isFalse,
      );
    },
  );
  for (final startLocal in [false, true]) {
    test(
      'same file does not swallow a new track tap (standalone: $startLocal)',
      () async {
        final local = 'tunehub-local:///${List.filled(64, '2').join()}';
        final a = LibraryReference(MusicKind.track, 'SC', _page);
        final b = LibraryReference(MusicKind.track, 'SC', _sameNamePage);
        final attachments = {a.key: local, b.key: local};
        final first = startLocal
            ? MusicItem(
                kind: MusicKind.track,
                name: 'Standalone',
                links: {localTrackProvider: local},
              )
            : MusicItem(
                kind: MusicKind.track,
                name: 'Online first',
                links: {'SC': _page},
              );
        final second = MusicItem(
          kind: MusicKind.track,
          name: 'Online second',
          links: {'SC': _sameNamePage},
        );
        final entered = Completer<void>(), release = Completer<void>();
        final container = ProviderContainer(
          overrides: [
            providerPolicyControllerProvider.overrideWith(_Offline.new),
            localTrackAttachmentsProvider.overrideWith(
              () => _MemoryAttachments(attachments),
            ),
            playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
            playbackResolverProvider.overrideWithValue((_) async {
              if (!entered.isCompleted) entered.complete();
              await release.future;
              return ExtractedMedia.localAudio(
                File('/app/private/test.mp3'),
                extension: 'mp3',
              );
            }),
          ],
        );
        addTearDown(container.dispose);
        await container.read(localTrackAttachmentsProvider.future);
        final controller = container.read(playbackControllerProvider.notifier);
        final firstPlay = controller.playTrack(first);
        await entered.future;
        final nextPlay = controller.playTrack(second);
        release.complete();
        await Future.wait([firstPlay, nextPlay]);
        expect(
          container.read(playbackControllerProvider).request?.item.name,
          second.name,
        );
        await controller.stop();
      },
    );
  }
}
