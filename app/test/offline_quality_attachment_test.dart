import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/library/application/local_track_attachments.dart';
import 'package:tunehub_app/features/library/application/download_quality_attachment.dart';
import 'package:tunehub_app/features/library/application/library_dependencies.dart';
import 'package:tunehub_app/features/library/application/playlists_controller.dart';
import 'package:tunehub_app/features/library/data/file_library_repository.dart';
import 'package:tunehub_app/features/library/data/file_playlist_repository.dart';
import 'package:tunehub_app/features/library/application/local_track_provider.dart';
import 'package:tunehub_app/features/library/data/direct_media_download.dart';
import 'package:tunehub_app/features/library/data/local_track_store.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/library/domain/local_track_attachment.dart';
import 'package:tunehub_app/features/library/domain/local_track_reference.dart';
import 'package:tunehub_app/features/media_extraction/domain/extracted_media.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extractor.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/application/playback_selection.dart';
import 'package:tunehub_app/features/playback/application/playback_discovery.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_core/tunehub_core.dart';

import 'playback_test.dart' show FakeBackend;

class _RealHttp extends HttpOverrides {}

class _Offline extends ProviderPolicyController {
  @override
  ProviderSelection build() => ProviderSelection(active: const []);
}

class _Online extends ProviderPolicyController {
  @override
  ProviderSelection build() => ProviderSelection(active: ['YM']);
}

class _Attached extends LocalTrackAttachmentController {
  @override
  Future<TrackAttachments> build() async => {
    anchor.key: 'tunehub-local:///${List.filled(64, 'c').join()}',
  };
}

class _MultipleAttached extends LocalTrackAttachmentController {
  _MultipleAttached(this.map);
  final TrackAttachments map;
  @override
  Future<TrackAttachments> build() async => map;
}

class _VideoBackend extends FakeBackend implements VideoPlaybackBackend {
  MediaFormat? companion;
  @override
  Future<void> openVideo(
    MediaFormat video, {
    MediaFormat? audio,
    required double volume,
  }) {
    companion = audio;
    return open(video, volume: volume);
  }
}

class _ForbiddenBackend extends _VideoBackend {
  @override
  Future<void> open(MediaFormat format, {double volume = 100}) async {
    opens++;
    openedFormat = format;
    failures.add(PlaybackFailure.initialFormatForbidden);
    await Future<void>.delayed(Duration.zero);
  }
}

const page = 'https://music.youtube.com/watch?v=abcdefghijk';
const anchorProvider = 'YM';
MusicItem get track => MusicItem(
  kind: MusicKind.track,
  name: 'Fixture',
  links: {anchorProvider: page},
);
LibraryReference get anchor =>
    LibraryReference(MusicKind.track, anchorProvider, page);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (compatible, exactPage) in [
    (true, true),
    (false, true),
    (true, false),
  ]) {
    test(
      'offline video pairs only compatible downloaded audio (duration=$compatible page=$exactPage)',
      () async {
        final picture = 'tunehub-local:///${List.filled(64, 'a').join()}';
        final low = 'tunehub-local:///${List.filled(64, 'b').join()}';
        final high = 'tunehub-local:///${List.filled(64, 'c').join()}';
        final map = {
          anchor.key: picture,
          attachmentQualityKey(
            anchor.key,
            AttachmentQualitySlot('YM', page, 'video', 'h264', null, 720).id,
          ): picture,
          attachmentQualityKey(
            anchor.key,
            AttachmentQualitySlot(
              'YM',
              exactPage
                  ? page
                  : 'https://music.youtube.com/watch?v=abcdefghijz',
              'audio',
              'AAC',
              64,
              null,
            ).id,
          ): low,
          attachmentQualityKey(
            anchor.key,
            AttachmentQualitySlot(
              'YM',
              exactPage
                  ? page
                  : 'https://music.youtube.com/watch?v=abcdefghijz',
              'audio',
              'AAC',
              128,
              null,
            ).id,
          ): high,
        };
        final opened = <_VideoBackend>[];
        final container = ProviderContainer(
          overrides: [
            localTrackAttachmentsProvider.overrideWith(
              () => _MultipleAttached(map),
            ),
            providerPolicyControllerProvider.overrideWith(_Offline.new),
            playbackDiscoveryEntryProvider.overrideWithValue(null),
            playbackBackendFactoryProvider.overrideWithValue(() {
              final backend = _VideoBackend();
              opened.add(backend);
              return backend;
            }),
            playbackResolverProvider.overrideWithValue((source) async {
              expect(source.provider, localTrackProvider);
              return ExtractedMedia.localFormats([
                if (source.url == picture)
                  MediaFormat.localVideo(
                    File('/tmp/picture.mp4'),
                    'mp4',
                    720,
                    reference: picture,
                    hasAudio: false,
                    durationMs: 180000,
                  )
                else
                  MediaFormat.localAudio(
                    File('/tmp/audio-${source.url == high}.m4a'),
                    'm4a',
                    reference: source.url,
                    durationMs: compatible ? 180000 : 1000,
                    bitrate: source.url == high ? 128 : 64,
                  ),
              ]);
            }),
          ],
        );
        addTearDown(container.dispose);
        await container.read(localTrackAttachmentsProvider.future);
        final playback = container.read(playbackControllerProvider.notifier);
        await playback.playTrack(track);
        final view = container.read(playbackControllerProvider);
        expect(view.phase, PlaybackPhase.active);
        expect(view.quality?.localReference, picture);
        expect(view.qualities, hasLength(3));
        expect(
          opened.single.companion?.raw['local_reference'],
          compatible && exactPage ? high : null,
        );
        final attachments = container.read(
          localTrackAttachmentsProvider.notifier,
        );
        expect(playback.localAssetInUse(picture), isTrue);
        expect(playback.localAssetInUse(high), compatible && exactPage);
        expect(attachments.canDeleteOffline(picture), isFalse);
        expect(attachments.canDeleteOffline(high), isFalse);
        await playback.switchQuality(
          view.qualities.singleWhere((q) => q.localReference == low),
        );
        expect(
          container.read(playbackControllerProvider).quality?.localReference,
          low,
        );
        await playback.stop();
        expect(playback.localAssetInUse(picture), isFalse);
        expect(playback.localAssetInUse(high), isFalse);
        expect(attachments.canDeleteOffline(picture), isTrue);
        expect(attachments.canDeleteOffline(high), isTrue);
      },
    );
  }

  for (final fromOnline in [false, true]) {
    test(
      'explicit restart opens the exact secondary quality after timeline mismatch (fromOnline=$fromOnline)',
      () async {
        final first = 'tunehub-local:///${List.filled(64, 'a').join()}';
        final second = 'tunehub-local:///${List.filled(64, 'b').join()}';
        final map = {
          anchor.key: first,
          attachmentQualityKey(
            anchor.key,
            AttachmentQualitySlot('YM', page, 'audio', 'aac', 64, null).id,
          ): first,
          attachmentQualityKey(
            anchor.key,
            AttachmentQualitySlot('YM', page, 'audio', 'aac', 128, null).id,
          ): second,
        };
        final backends = <FakeBackend>[];
        final container = ProviderContainer(
          overrides: [
            localTrackAttachmentsProvider.overrideWith(
              () => _MultipleAttached(map),
            ),
            providerPolicyControllerProvider.overrideWith(_Online.new),
            playbackDiscoveryEntryProvider.overrideWithValue(null),
            playbackBackendFactoryProvider.overrideWithValue(() {
              final backend = FakeBackend(
                initial: PlaybackSnapshot(
                  playing: true,
                  ready: true,
                  duration: Duration(seconds: backends.isEmpty ? 180 : 5),
                ),
              );
              backends.add(backend);
              return backend;
            }),
            playbackResolverProvider.overrideWithValue((source) async {
              if (source.provider == localTrackProvider) {
                return ExtractedMedia.localFormats([
                  MediaFormat.localAudio(
                    File(
                      '/tmp/${source.url == first ? 'first' : 'second'}.aac',
                    ),
                    'aac',
                    reference: source.url,
                  ),
                ]);
              }
              return ExtractedMedia.fromJson({
                'formats': [
                  {
                    'format_id': '140',
                    'url': 'https://media.example.test/audio',
                    'protocol': 'https',
                    'acodec': 'aac',
                    'vcodec': 'none',
                    'abr': 128,
                  },
                ],
              }, extractedAt: DateTime.now().toUtc());
            }),
          ],
        );
        addTearDown(container.dispose);
        await container.read(localTrackAttachmentsProvider.future);
        final controller = container.read(playbackControllerProvider.notifier);
        if (fromOnline) {
          await controller.playVerifiedSource(track, 'YM', page);
          await controller.switchSource(localTrackProvider, second);
          expect(
            container.read(playbackControllerProvider).sourceIssue,
            SourceSwitchIssue.timelineMismatch,
          );
          expect(
            container.read(playbackControllerProvider).request?.source.provider,
            'YM',
          );
          expect(backends.first.disposed, isFalse);
          await controller.switchSource(
            localTrackProvider,
            second,
            restart: true,
          );
          expect(
            container.read(playbackControllerProvider).request?.source.url,
            second,
          );
        } else {
          await controller.playTrack(track);
          final quality = container
              .read(playbackControllerProvider)
              .qualities
              .singleWhere((q) => q.localReference == second);
          await controller.switchQuality(quality);
          expect(
            container.read(playbackControllerProvider).rejectedQuality,
            same(quality),
          );
          expect(backends.first.disposed, isFalse);
          await controller.switchQuality(quality, restart: true);
        }
        final view = container.read(playbackControllerProvider);
        expect(view.phase, PlaybackPhase.active);
        expect(view.snapshot.duration, const Duration(seconds: 5));
        expect(view.snapshot.position, Duration.zero);
        expect(view.quality?.localReference, second);
        expect(backends.first.disposed, isTrue);
        expect(view.rejectedQuality, isNull);
      },
    );
  }

  for (final (fallbackFails, freshDirect) in [
    (false, true),
    (false, false),
    (true, true),
    (true, false),
  ]) {
    test(
      'local-to-YM direct 403 re-extracts and tries one different eligible rendition (failure=$fallbackFails freshDirect=$freshDirect)',
      () async {
        final backends = <_VideoBackend>[];
        var extractions = 0;
        final container = ProviderContainer(
          overrides: [
            localTrackAttachmentsProvider.overrideWith(_Attached.new),
            providerPolicyControllerProvider.overrideWith(_Online.new),
            playbackDiscoveryEntryProvider.overrideWithValue(null),
            playbackBackendFactoryProvider.overrideWithValue(() {
              final b =
                  (backends.length == 1 ||
                      fallbackFails && backends.length == 2)
                  ? _ForbiddenBackend()
                  : _VideoBackend();
              backends.add(b);
              return b;
            }),
            playbackResolverProvider.overrideWithValue((source) async {
              if (source.provider == localTrackProvider) {
                return ExtractedMedia.localAudio(
                  File('/tmp/fixture.mp3'),
                  extension: 'mp3',
                );
              }
              extractions++;
              return ExtractedMedia.fromJson({
                'formats': [
                  {
                    'format_id': '251',
                    'url': extractions == 2 && freshDirect
                        ? 'https://media.example.test/fresh-direct'
                        : 'https://media.example.test/direct',
                    'protocol': 'https',
                    'acodec': 'opus',
                    'vcodec': 'none',
                    'abr': 160,
                  },
                  {
                    'format_id': '233',
                    'url': 'https://media.example.test/playlist.m3u8',
                    'protocol': 'm3u8_native',
                    'acodec': 'aac',
                    'vcodec': 'none',
                    'abr': 64,
                  },
                  {
                    'format_id': '234',
                    'url': 'https://media.example.test/protected.m3u8',
                    'protocol': 'm3u8_native',
                    'acodec': 'aac',
                    'vcodec': 'none',
                    'has_drm': true,
                    'abr': 256,
                  },
                ],
              }, extractedAt: DateTime.now().toUtc());
            }),
          ],
        );
        addTearDown(container.dispose);
        await container.read(localTrackAttachmentsProvider.future);
        final controller = container.read(playbackControllerProvider.notifier);
        await controller.playTrack(track);
        await controller.switchSource('YM', page);
        final view = container.read(playbackControllerProvider);
        expect(extractions, 2);
        expect(backends, hasLength(3));
        expect(backends[1].openedFormat?.id, '251');
        expect(backends[2].openedFormat?.id, freshDirect ? '251' : '233');
        expect(
          backends[1].openedFormat?.url,
          isNot(backends[2].openedFormat?.url),
        );
        expect(backends[1].disposed, isTrue);
        expect(
          view.request?.source.provider,
          fallbackFails ? localTrackProvider : 'YM',
        );
        expect(backends.first.disposed, !fallbackFails);
        if (fallbackFails) expect(view.sourceFailureCode, 'access_denied');
        expect(view.snapshot.playing, isTrue);
      },
    );
  }

  test(
    'a failed staged return to online keeps the local file playing and allows an explicit cold restart',
    () async {
      var attempts = 0;
      final backends = <_VideoBackend>[];
      final container = ProviderContainer(
        overrides: [
          localTrackAttachmentsProvider.overrideWith(_Attached.new),
          providerPolicyControllerProvider.overrideWith(_Online.new),
          playbackDiscoveryEntryProvider.overrideWithValue(null),
          playbackBackendFactoryProvider.overrideWithValue(() {
            final b = _VideoBackend();
            backends.add(b);
            return b;
          }),
          playbackResolverProvider.overrideWithValue((source) async {
            if (source.provider == localTrackProvider) {
              return ExtractedMedia.localAudio(
                File('/tmp/fixture.mp3'),
                extension: 'mp3',
              );
            }
            if (++attempts == 1) {
              throw const ExtractionException('access_denied');
            }
            return _onlineMedia();
          }),
        ],
      );
      addTearDown(container.dispose);
      await container.read(localTrackAttachmentsProvider.future);
      final playback = container.read(playbackControllerProvider.notifier);
      await playback.playTrack(track);
      await playback.switchSource('YM', page);
      expect(
        container.read(playbackControllerProvider).request?.source.provider,
        localTrackProvider,
      );
      expect(
        container.read(playbackControllerProvider).sourceFailureCode,
        'access_denied',
      );
      expect(backends.single.snapshot.playing, isTrue);
      await playback.switchSource('YM', page, restart: true);
      expect(attempts, 2);
      expect(
        container.read(playbackControllerProvider).request?.source.provider,
        'YM',
      );
      expect(backends.first.disposed, isTrue);
    },
  );

  for (final code in ['network_error', 'access_denied', 'bot_confirmation']) {
    test(
      'local-to-online prepares once more only for transient $code',
      () async {
        var attempts = 0;
        final backends = <_VideoBackend>[];
        final container = ProviderContainer(
          overrides: [
            localTrackAttachmentsProvider.overrideWith(_Attached.new),
            providerPolicyControllerProvider.overrideWith(_Online.new),
            playbackDiscoveryEntryProvider.overrideWithValue(null),
            playbackBackendFactoryProvider.overrideWithValue(() {
              final b = _VideoBackend();
              backends.add(b);
              return b;
            }),
            playbackResolverProvider.overrideWithValue((source) async {
              if (source.provider == localTrackProvider) {
                return ExtractedMedia.localAudio(
                  File('/tmp/fixture.mp3'),
                  extension: 'mp3',
                );
              }
              if (++attempts == 1) throw ExtractionException(code);
              return _onlineMedia();
            }),
          ],
        );
        addTearDown(container.dispose);
        await container.read(localTrackAttachmentsProvider.future);
        final playback = container.read(playbackControllerProvider.notifier);
        await playback.playTrack(track);
        await playback.switchSource('YM', page);
        final transient = code == 'network_error';
        expect(attempts, transient ? 2 : 1);
        expect(
          container.read(playbackControllerProvider).request?.source.provider,
          transient ? 'YM' : localTrackProvider,
        );
        expect(backends.first.disposed, transient);
      },
    );
  }

  test(
    'local video can switch to a verified audio-only online source',
    () async {
      final container = ProviderContainer(
        overrides: [
          localTrackAttachmentsProvider.overrideWith(_Attached.new),
          providerPolicyControllerProvider.overrideWith(_Online.new),
          playbackDiscoveryEntryProvider.overrideWithValue(null),
          playbackBackendFactoryProvider.overrideWithValue(_VideoBackend.new),
          playbackResolverProvider.overrideWithValue((source) async {
            if (source.provider == localTrackProvider) {
              return ExtractedMedia.localFormats([
                MediaFormat.localVideo(
                  File('/tmp/fixture.mp4'),
                  'mp4',
                  120,
                  reference: source.url,
                ),
              ]);
            }
            return _onlineMedia();
          }),
        ],
      );
      addTearDown(container.dispose);
      await container.read(localTrackAttachmentsProvider.future);
      final playback = container.read(playbackControllerProvider.notifier);
      await playback.playTrack(track);
      expect(
        container.read(playbackControllerProvider).quality?.mode,
        PlaybackMode.video,
      );
      await playback.switchSource('YM', page);
      expect(
        container.read(playbackControllerProvider).quality?.mode,
        PlaybackMode.audio,
      );
      expect(
        container.read(playbackControllerProvider).request?.source.provider,
        'YM',
      );
    },
  );

  test(
    'a possible download saves only the exact playing page independently of the original track',
    () async {
      final temp = await Directory.systemTemp.createTemp('possible-download-');
      addTearDown(() => temp.delete(recursive: true));
      final library = FileLibraryRepository(File('${temp.path}/library.json'));
      final playlists = FilePlaylistRepository(
        File('${temp.path}/playlists.json'),
      );
      final original = MusicItem(
        kind: MusicKind.track,
        name: 'Original',
        links: {'Y': 'https://www.youtube.com/watch?v=abcdefghijz'},
      );
      await library.save(original, 'Y', enabled: {'Y'});
      final possible = MusicItem(
        kind: MusicKind.track,
        name: 'Candidate',
        links: {'YM': page, ...original.links},
        source: {
          'candidate': true,
          'link_provenance': {'Y': 'shared_id_alias'},
        },
      );
      final request = PlaybackRequest(
        possible,
        const PlaybackSource('YM', page),
        possible: true,
      );
      final target = qualityDownloadTargetFor(request)!;
      expect(target.separate, isTrue);
      expect(target.item.links, {'YM': page});
      final trackedLink = MusicItem(
        kind: MusicKind.track,
        name: 'Candidate',
        links: {'YM': '$page&si=tracking'},
      );
      final normalized = qualityDownloadTargetFor(
        PlaybackRequest(
          trackedLink,
          PlaybackSource('YM', '$page&si=tracking'),
          possible: true,
        ),
      );
      expect(normalized?.anchor.key, anchor.key);
      expect(target.item.source['candidate'], isNull);
      final result = await collectionDownloadDestination(
        target.item,
        target.anchor,
        library,
        playlists,
      );
      expect(result.anchor.key, anchor.key);
      await result.ensureSaved();
      expect(
        (await library.read()).entries.map((e) => e.reference.provider),
        containsAll(['Y', 'YM']),
      );
      expect((await library.read()).entries, hasLength(2));
      expect(
        qualityDownloadTargetFor(
          PlaybackRequest(
            possible,
            const PlaybackSource(
              'YM',
              'https://music.youtube.com/watch?v=abcdefghijz',
            ),
            possible: true,
          ),
        ),
        isNull,
      );
    },
  );

  test(
    'successful download saves an absent track but does not duplicate playlist-only tracks',
    () async {
      final temp = await Directory.systemTemp.createTemp('offline-auto-save-');
      addTearDown(() => temp.delete(recursive: true));
      final store = LocalTrackStore(Directory('${temp.path}/assets'));
      final library = FileLibraryRepository(File('${temp.path}/library.json'));
      final lists = FilePlaylistRepository(File('${temp.path}/lists.json'));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        if (request.uri.path == '/bad') {
          request.response.write('<html>no audio</html>');
        } else {
          await request.response.addStream(
            File('test/fixtures/local_tagged_audio.mp3').openRead(),
          );
        }
        await request.response.close();
      });
      final container = ProviderContainer(
        overrides: [
          localTrackStoreProvider.overrideWith((_) async => store),
          libraryRepositoryProvider.overrideWithValue(library),
          playlistRepositoryProvider.overrideWithValue(lists),
        ],
      );
      addTearDown(container.dispose);
      final playlistId = await lists.create('Private');
      final other = MusicItem(
        kind: MusicKind.track,
        name: 'Playlist track',
        links: {'YM': 'https://music.youtube.com/watch?v=abcdefghijz'},
      );
      final otherAnchor = LibraryReference(
        MusicKind.track,
        'YM',
        other.links['YM']!,
      );
      await lists.addTrack(playlistId, other, otherAnchor, enabled: {'YM'});
      Future<void> download(
        MusicItem item,
        LibraryReference reference,
        String path,
      ) => HttpOverrides.runWithHttpOverrides(
        () => container
            .read(qualityDownloadProvider)()
            .run(
              url: Uri.http('127.0.0.1:${server.port}', path),
              item: item,
              anchor: reference,
              slot: AttachmentQualitySlot(
                'YM',
                reference.url,
                'audio',
                'aac',
                128,
                null,
              ),
              onProgress: (_, _) {},
              onFinishing: () {},
            ),
        _RealHttp(),
      );
      await expectLater(download(track, anchor, '/bad'), throwsA(anything));
      expect((await library.read()).entries, isEmpty);
      await download(track, anchor, '/ok.mp3');
      expect((await library.read()).entries.single.reference.key, anchor.key);
      await download(track, anchor, '/ok.mp3');
      expect((await library.read()).entries, hasLength(1));
      await download(other, otherAnchor, '/ok.mp3');
      expect((await library.read()).entries, hasLength(1));
      expect((await lists.read()).find(playlistId)!.tracks, hasLength(1));
      final map = container.read(localTrackAttachmentsProvider).requireValue;
      expect(map[otherAnchor.key], map[anchor.key]);
    },
  );

  test(
    'explicit file URLs attach independent audio and muxed video qualities after restart',
    () async {
      final temp = await Directory.systemTemp.createTemp('offline-qualities-');
      addTearDown(() => temp.delete(recursive: true));
      final root = Directory('${temp.path}/assets');
      final store = LocalTrackStore(root);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final name = request.uri.pathSegments.last;
        if (const {
          'local_tagged_audio.mp3',
          'local_tone.aac',
          'local_video_tone.mp4',
        }.contains(name)) {
          final f = File('test/fixtures/$name');
          request.response.contentLength = await f.length();
          await request.response.addStream(f.openRead());
        } else {
          request.response.write('<html>not media</html>');
        }
        await request.response.close();
      });
      Uri url(String path) => Uri.http('127.0.0.1:${server.port}', path);
      final slots = [
        AttachmentQualitySlot('YM', page, 'audio', 'mp3', 128, null),
        AttachmentQualitySlot('YM', page, 'audio', 'aac', 320, null),
        AttachmentQualitySlot('YM', page, 'video', 'h264', null, 720),
      ];
      final filenames = [
        'local_tagged_audio.mp3',
        'local_tone.aac',
        'local_video_tone.mp4',
      ];
      final container = ProviderContainer(
        overrides: [localTrackStoreProvider.overrideWith((_) async => store)],
      );
      final controller = container.read(localTrackAttachmentsProvider.notifier);
      final files = <String>[];
      for (var i = 0; i < slots.length; i++) {
        final draft = await HttpOverrides.runWithHttpOverrides(
          () => DirectMediaDownload().prepare(
            store,
            url('/${filenames[i]}'),
            video: i == 2,
            onProgress: (_, _) {},
          ),
          _RealHttp(),
        );
        await store.commit(draft);
        final reference = draft.item.links[localTrackProvider]!;
        files.add(reference);
        await controller.attachQuality(anchor, slots[i].id, reference);
        await draft.dispose();
      }
      expect(files.toSet(), hasLength(3));
      expect(
        await File('${root.path}/attachments.json').readAsString(),
        isNot(contains('127.0.0.1')),
      );
      container.dispose();
      await server.close(force: true);
      final opened = <_VideoBackend>[];
      final reopened = ProviderContainer(
        overrides: [
          localTrackStoreProvider.overrideWith(
            (_) async => LocalTrackStore(root),
          ),
          providerPolicyControllerProvider.overrideWith(_Offline.new),
          playbackDiscoveryEntryProvider.overrideWithValue(null),
          playbackBackendFactoryProvider.overrideWithValue(() {
            final b = _VideoBackend();
            opened.add(b);
            return b;
          }),
        ],
      );
      addTearDown(reopened.dispose);
      final map = await reopened.read(localTrackAttachmentsProvider.future);
      expect(localQualityReferences(track, map), files);
      expect(qualitySlotsForFile(track, map, files[1]).single.id, slots[1].id);
      expect(qualitySlotsForFile(track, map, files[2]).single.height, 720);
      final unrelated = MusicItem(
        kind: MusicKind.track,
        name: track.name,
        links: {'YM': 'https://music.youtube.com/watch?v=abcdefghijz'},
      );
      expect(localQualityReferences(unrelated, map), isEmpty);
      final playback = reopened.read(playbackControllerProvider.notifier);
      await playback.playTrack(withAttachedAudio(track, map));
      final view = reopened.read(playbackControllerProvider);
      expect(view.phase, PlaybackPhase.active);
      expect(view.qualities, hasLength(3));
      await playback.switchQuality(view.qualities.last);
      expect(
        reopened.read(playbackControllerProvider).quality?.mode,
        PlaybackMode.video,
      );
      expect(reopened.read(playbackControllerProvider).quality?.height, 120);
      expect(opened.last.openedFormat?.appOwnedFile, isNotNull);
      await playback.stop();
      await reopened
          .read(localTrackAttachmentsProvider.notifier)
          .detachQuality(anchor, slots[1].id);
      expect(
        localQualityReferences(
          track,
          reopened.read(localTrackAttachmentsProvider).requireValue,
        ),
        [files[0], files[2]],
      );
      expect(await store.mediaFor(files[1]), isNotNull);
    },
  );

  test('cancel never publishes a partial attachment or staging file', () async {
    final root = await Directory.systemTemp.createTemp('offline-cancel-');
    addTearDown(() => root.delete(recursive: true));
    final store = LocalTrackStore(root);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final bytes = await File(
      'test/fixtures/local_tagged_audio.mp3',
    ).readAsBytes();
    server.listen((request) async {
      try {
        request.response.bufferOutput = false;
        request.response.contentLength = bytes.length * 2;
        request.response.add(bytes);
        await request.response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        request.response.add(bytes);
        await request.response.close();
      } catch (_) {
        /* client cancelled */
      }
    });
    final download = HttpOverrides.runWithHttpOverrides(
      DirectMediaDownload.new,
      _RealHttp(),
    );
    await expectLater(
      download.prepare(
        store,
        Uri.http('127.0.0.1:${server.port}', '/audio.mp3'),
        video: false,
        onProgress: (received, _) {
          if (received > 0) download.cancel();
        },
      ),
      throwsA(anything),
    );
    expect(await root.list().toList(), isEmpty);
  });
}

ExtractedMedia _onlineMedia() => ExtractedMedia.fromJson({
  'formats': [
    {
      'format_id': '140',
      'url': 'https://media.example.test/aac',
      'protocol': 'https',
      'acodec': 'aac',
      'vcodec': 'none',
      'abr': 128,
    },
  ],
}, extractedAt: DateTime.now().toUtc());
