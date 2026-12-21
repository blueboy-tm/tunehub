import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/library/application/library_dependencies.dart';
import 'package:tunehub_app/features/library/application/local_track_provider.dart';
import 'package:tunehub_app/features/library/application/playlists_controller.dart';
import 'package:tunehub_app/features/library/application/saved_items_controller.dart';
import 'package:tunehub_app/features/library/data/file_library_repository.dart';
import 'package:tunehub_app/features/library/data/file_playlist_repository.dart';
import 'package:tunehub_app/features/library/data/local_track_store.dart';
import 'package:tunehub_app/features/library/domain/local_track_reference.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/data/local_playback_http_session.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';

import 'playback_test.dart' show FakeBackend;

class _Offline extends ProviderPolicyController {
  @override
  ProviderSelection build() => ProviderSelection(active: const []);
}

class _LoopbackOnlyTestOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'imports tags and embedded art and uses a private audio copy in both destinations',
    () async {
      final temp = await Directory.systemTemp.createTemp('local-track-test-');
      addTearDown(() => temp.delete(recursive: true));
      final original = await File(
        'test/fixtures/local_tagged_audio.mp3',
      ).copy('${temp.path}/arbitrary name.mp3');
      final root = Directory('${temp.path}/imported');
      final store = LocalTrackStore(root);
      final draft = await store.prepare(XFile(original.path));
      expect(draft.item.name, 'Local fixture title');
      expect(draft.item.artists, ['Local fixture artist']);
      expect(draft.item.source['album'], 'Local fixture album');
      expect(draft.cover, isNotNull);
      final reference = savedItemReference(
        draft.item,
        ProviderSelection(active: []),
      )!;
      expect(reference.provider, localTrackProvider);
      expect(reference.url, isNot(contains(original.path)));
      expect(await store.mediaFor(reference.url), isNull);
      await store.commit(draft);
      final equal = await store.prepare(XFile(original.path));
      expect(equal.item.links, draft.item.links);
      await store.commit(equal);
      await equal.dispose();
      await draft.dispose();
      await original.delete();

      final reopened = LocalTrackStore(root);
      final copy = (await reopened.mediaFor(reference.url))!;
      expect(await copy.exists(), isTrue);
      expect(await reopened.artworkFor(reference.url), isNotNull);
      expect(
        (await reopened.tagsFor(reference.url))?['album'],
        'Local fixture album',
      );
      final library = FileLibraryRepository(File('${temp.path}/library.json'));
      final playlists = FilePlaylistRepository(
        File('${temp.path}/playlists.json'),
      );
      final backend = FakeBackend();
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(_Offline.new),
          libraryRepositoryProvider.overrideWithValue(library),
          playlistRepositoryProvider.overrideWithValue(playlists),
          localTrackStoreProvider.overrideWith((ref) async => reopened),
          playbackBackendFactoryProvider.overrideWithValue(() => backend),
        ],
      );
      addTearDown(container.dispose);
      await container
          .read(savedItemsControllerProvider.notifier)
          .setSaved(draft.item, reference, saved: true);
      final controller = container.read(playlistsControllerProvider);
      final playlist = await controller.create('Offline fixture');
      await controller.addTrack(playlist, draft.item, reference);
      final saved = (await library.read()).entryFor(reference)!.project({})!;
      final queued = (await playlists.read())
          .find(playlist)!
          .tracks
          .single
          .entry
          .project({})!;
      expect(queued.links, saved.links);
      final playback = container.read(playbackControllerProvider.notifier);
      await playback.playTrack(queued);
      expect(
        container.read(playbackControllerProvider).phase,
        PlaybackPhase.active,
      );
      expect(backend.opens, 1);
      await playback.stop();

      final relay = await LocalPlaybackHttpSession.start(copy);
      addTearDown(relay.close);
      final client = HttpOverrides.runWithHttpOverrides(
        HttpClient.new,
        _LoopbackOnlyTestOverrides(),
      );
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(relay.playerUrl);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-15');
      final response = await req.close();
      expect(response.statusCode, HttpStatus.partialContent);
      final bytes = await response.expand((x) => x).toList();
      expect(bytes, (await copy.readAsBytes()).take(16));
      final wrong = await (await client.getUrl(
        relay.playerUrl.replace(path: '/other'),
      )).close();
      expect(wrong.statusCode, HttpStatus.notFound);
      await wrong.drain<void>();
    },
  );

  test('does not import remote playlists or renamed non-audio files', () async {
    final temp = await Directory.systemTemp.createTemp('invalid-local-track-');
    addTearDown(() => temp.delete(recursive: true));
    final input = await File(
      '${temp.path}/bad.mp3',
    ).writeAsString('#EXTM3U\nhttps://example.test/other');
    final store = LocalTrackStore(Directory('${temp.path}/owned'));
    await expectLater(
      store.prepare(XFile(input.path)),
      throwsA(
        isA<LocalImportException>().having(
          (e) => e.issue,
          'issue',
          LocalImportIssue.unsupported,
        ),
      ),
    );
    expect(await store.root.list().toList(), isEmpty);
  });
  test(
    'import recognizes an MP3 copied by Files without a reliable suffix',
    () async {
      final temp = await Directory.systemTemp.createTemp('local-alias-test-');
      addTearDown(() => temp.delete(recursive: true));
      final file = await File(
        'test/fixtures/local_tagged_audio.mp3',
      ).copy('${temp.path}/Picked audio');
      final store = LocalTrackStore(Directory('${temp.path}/owned'));
      final draft = await store.prepare(XFile(file.path));
      await store.commit(draft);
      expect(draft.item.name, 'Local fixture title');
      expect(draft.cover, isNotNull);
      expect(
        (await store.mediaFor(draft.item.links[localTrackProvider]!))?.path,
        endsWith('audio.mp3'),
      );
    },
  );

  test(
    'AAC audio is accepted and size and format failures stay distinct',
    () async {
      final temp = await Directory.systemTemp.createTemp('local-types-test-');
      addTearDown(() => temp.delete(recursive: true));
      final store = LocalTrackStore(Directory('${temp.path}/owned'));
      final aac = await store.prepare(XFile('test/fixtures/local_tone.aac'));
      addTearDown(aac.dispose);
      await store.commit(aac);
      expect(
        (await store.mediaFor(aac.item.links[localTrackProvider]!))?.path,
        endsWith('audio.aac'),
      );
      final large = _ReportedLargeFile();
      await expectLater(
        store.prepare(large),
        throwsA(
          isA<LocalImportException>().having(
            (e) => e.issue,
            'issue',
            LocalImportIssue.tooLarge,
          ),
        ),
      );
    },
  );
  test('MP3 import finds real frames after ID3 and padding', () async {
    final temp = await Directory.systemTemp.createTemp('mp3-padding-');
    addTearDown(() => temp.delete(recursive: true));
    final bytes = await File(
      'test/fixtures/local_tagged_audio.mp3',
    ).readAsBytes();
    expect(String.fromCharCodes(bytes.take(3)), 'ID3');
    var payloadSize = 0;
    for (final byte in bytes.skip(6).take(4)) {
      payloadSize = payloadSize * 128 + byte;
    }
    final at = 10 + payloadSize;
    final fixture = await File('${temp.path}/padded.mp3').writeAsBytes([
      ...bytes.take(at),
      ...List.filled(4096, 0),
      ...bytes.skip(at),
    ]);
    final store = LocalTrackStore(Directory('${temp.path}/owned'));
    final draft = await store.prepare(XFile(fixture.path));
    addTearDown(draft.dispose);
    await store.commit(draft);
    expect(
      (await store.mediaFor(draft.item.links[localTrackProvider]!))?.path,
      endsWith('audio.mp3'),
    );
  });
  test(
    'WebM with an MP3 name is saved as WebM and played from the private copy',
    () async {
      final temp = await Directory.systemTemp.createTemp('webm-mp3-name-');
      addTearDown(() => temp.delete(recursive: true));
      final original = await File(
        'test/fixtures/local_webm_tone.webm',
      ).copy('${temp.path}/audio.mp3');
      final store = LocalTrackStore(Directory('${temp.path}/owned'));
      final draft = await store.prepare(XFile(original.path));
      addTearDown(draft.dispose);
      await store.commit(draft);
      final reference = draft.item.links[localTrackProvider]!;
      expect((await store.mediaFor(reference))?.path, endsWith('audio.webm'));
      final backend = FakeBackend();
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(_Offline.new),
          localTrackStoreProvider.overrideWith((ref) async => store),
          playbackBackendFactoryProvider.overrideWithValue(() => backend),
        ],
      );
      addTearDown(container.dispose);
      await original.delete();
      final playback = container.read(playbackControllerProvider.notifier);
      await playback.playTrack(draft.item);
      expect(
        container.read(playbackControllerProvider).phase,
        PlaybackPhase.active,
      );
      expect(backend.opens, 1);
      await playback.stop();
    },
  );
}

class _ReportedLargeFile extends Fake implements XFile {
  @override
  String get name => 'oversize.mp3';
  @override
  Future<int> length() async => LocalTrackStore.maxAudioBytes + 1;
}
