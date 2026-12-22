import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/storage/offline_hls_manifest.dart';
import 'package:tunehub_app/features/library/application/local_track_provider.dart';
import 'package:tunehub_app/features/library/data/direct_media_download.dart';
import 'package:tunehub_app/features/library/data/local_track_store.dart';
import 'package:tunehub_app/features/library/domain/local_track_reference.dart';
import 'package:tunehub_app/features/media_extraction/domain/extracted_media.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/application/playback_selection.dart';
import 'package:tunehub_app/features/playback/data/local_playback_http_session.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/library/domain/local_track_attachment.dart';

class _RealHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'independent local video and audio sessions serve their own bytes',
    () async {
      final video = File('test/fixtures/local_hls_video_only/segment0.m4s');
      final audio = File('test/fixtures/local_audio_tone.m4a');
      final videoSession = await LocalPlaybackHttpSession.start(video);
      addTearDown(videoSession.close);
      final audioSession = await LocalPlaybackHttpSession.start(audio);
      addTearDown(audioSession.close);
      expect(
        videoSession.playerUrl.authority,
        isNot(audioSession.playerUrl.authority),
      );
      final client = HttpOverrides.runWithHttpOverrides(
        HttpClient.new,
        _RealHttp(),
      );
      addTearDown(() => client.close(force: true));
      for (final (session, file) in [
        (videoSession, video),
        (audioSession, audio),
      ]) {
        final request = await client.getUrl(session.playerUrl);
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-15');
        final response = await request.close();
        expect(response.statusCode, HttpStatus.partialContent);
        final bytes = await response.expand((chunk) => chunk).toList();
        expect(bytes, (await file.readAsBytes()).take(16));
      }
    },
  );

  for (final malformed in [false, true]) {
    test(
      'rejects ${malformed ? 'ID3 without audio' : 'audio-only HLS assigned to video'}',
      () async {
        final root = await Directory.systemTemp.createTemp('invalid-hls-');
        addTearDown(() => root.delete(recursive: true));
        final store = LocalTrackStore(root);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          if (req.uri.path == '/download') {
            // Deliberately no M3U8 extension or MIME type.
            req.response.write(
              '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:1,\nsegment?token=synthetic\n#EXT-X-ENDLIST\n',
            );
          } else if (malformed) {
            req.response.add([73, 68, 51, 4, 0, 0, 0, 0, 0, 0, 1, 2, 3, 4]);
          } else {
            // Real audio TS, but selected quality wants video.
            await req.response.addStream(
              File('test/fixtures/local_hls_ts/segment0.ts').openRead(),
            );
          }
          await req.response.close();
        });
        await expectLater(
          HttpOverrides.runWithHttpOverrides(
            () => DirectMediaDownload().prepare(
              store,
              Uri.http('127.0.0.1:${server.port}', '/download'),
              video: !malformed,
              onProgress: (_, _) {},
            ),
            _RealHttp(),
          ),
          throwsFormatException,
        );
        expect(await root.list().toList(), isEmpty);
      },
    );
  }

  test(
    'sniffs an unlabeled playlist without writing the upstream manifest to disk',
    () async {
      final root = await Directory.systemTemp.createTemp('sniff-hls-');
      addTearDown(() => root.delete(recursive: true));
      final store = LocalTrackStore(root);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/download') {
          req.response.write(
            '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:1,\nsegment?token=synthetic\n#EXT-X-ENDLIST\n',
          );
        } else {
          final staged = await root
              .list(recursive: true)
              .where((e) => e is File)
              .toList();
          expect(staged, isEmpty);
          await req.response.addStream(
            File('test/fixtures/local_hls_ts/segment0.ts').openRead(),
          );
        }
        await req.response.close();
      });
      final draft = await HttpOverrides.runWithHttpOverrides(
        () => DirectMediaDownload().prepare(
          store,
          Uri.http('127.0.0.1:${server.port}', '/download'),
          video: false,
          onProgress: (_, _) {},
        ),
        _RealHttp(),
      );
      try {
        await store.commit(draft);
        final media = (await store.mediaFor(
          draft.item.links[localTrackProvider]!,
        ))!;
        expect(await media.readAsString(), isNot(contains('synthetic')));
      } finally {
        await draft.dispose();
      }
    },
  );

  test(
    'a mislabeled nested playlist is rejected before a part file is created',
    () async {
      final root = await Directory.systemTemp.createTemp('nested-hls-');
      addTearDown(() => root.delete(recursive: true));
      final store = LocalTrackStore(root);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final inspected = Completer<void>();
      server.listen((req) async {
        if (req.uri.path == '/index.m3u8') {
          req.response.write(
            '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:1,\nsegment\n#EXT-X-ENDLIST\n',
          );
          await req.response.close();
          return;
        }
        try {
          req.response.bufferOutput = false;
          req.response.headers.contentType = ContentType.binary;
          req.response.write(
            '#EXTM3U\n#EXTINF:1,\nhttps://example.invalid/chunk?token=synthetic\n${'#line\n' * 80}',
          );
          await req.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 60));
          final files = await root
              .list(recursive: true)
              .where((e) => e is File)
              .toList();
          expect(files, isEmpty);
        } finally {
          if (!inspected.isCompleted) inspected.complete();
          try {
            await req.response.close();
          } catch (_) {}
        }
      });
      await expectLater(
        HttpOverrides.runWithHttpOverrides(
          () => DirectMediaDownload().prepare(
            store,
            Uri.http('127.0.0.1:${server.port}', '/index.m3u8'),
            video: false,
            onProgress: (_, _) {},
          ),
          _RealHttp(),
        ),
        throwsFormatException,
      );
      await inspected.future.timeout(const Duration(seconds: 2));
      expect(await root.list().toList(), isEmpty);
    },
  );

  test(
    'complete video-only MP4 is accepted only as video, truncated file rejected',
    () async {
      final root = await Directory.systemTemp.createTemp('video-only-audio-');
      addTearDown(() => root.delete(recursive: true));
      final store = LocalTrackStore(root);
      final bytes = <int>[];
      for (final segment in ['init.mp4', 'segment0.m4s', 'segment1.m4s']) {
        bytes.addAll(
          await File(
            'test/fixtures/local_hls_video_only/$segment',
          ).readAsBytes(),
        );
      }
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response.headers.contentType = ContentType('audio', 'mp4');
        req.response.add(
          req.uri.path == '/truncated.mp4'
              ? bytes.sublist(0, bytes.length - 1)
              : bytes,
        );
        await req.response.close();
      });
      await expectLater(
        HttpOverrides.runWithHttpOverrides(
          () => DirectMediaDownload().prepare(
            store,
            Uri.http('127.0.0.1:${server.port}', '/video.m4a'),
            video: false,
            onProgress: (_, _) {},
          ),
          _RealHttp(),
        ),
        throwsA(isA<LocalImportException>()),
      );
      expect(await root.list().toList(), isEmpty);

      await expectLater(
        HttpOverrides.runWithHttpOverrides(
          () => DirectMediaDownload().prepare(
            store,
            Uri.http('127.0.0.1:${server.port}', '/truncated.mp4'),
            video: true,
            onProgress: (_, _) {},
          ),
          _RealHttp(),
        ),
        throwsA(isA<LocalImportException>()),
      );
      final draft = await HttpOverrides.runWithHttpOverrides(
        () => DirectMediaDownload().prepare(
          store,
          Uri.http('127.0.0.1:${server.port}', '/video.mp4'),
          video: true,
          onProgress: (_, _) {},
        ),
        _RealHttp(),
      );
      final reference = draft.item.links[localTrackProvider]!;
      await store.commit(draft);
      await draft.dispose();
      expect((await store.tagsFor(reference))?['has_audio'], isFalse);
      expect((await store.tagsFor(reference))?['duration_ms'], 2000);
      final container = ProviderContainer(
        overrides: [localTrackStoreProvider.overrideWith((_) async => store)],
      );
      addTearDown(container.dispose);
      final media = await container.read(playbackResolverProvider)(
        PlaybackSource(localTrackProvider, reference),
      );
      expect(media.formats.single.kind, MediaFormatKind.video);
    },
  );

  test(
    'unsolicited complete-range HLS chunk must actually deliver every declared byte',
    () async {
      final root = await Directory.systemTemp.createTemp('hls-truncated-206-');
      addTearDown(() => root.delete(recursive: true));
      final store = LocalTrackStore(root);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final segment = await File(
        'test/fixtures/local_hls_ts/segment0.ts',
      ).readAsBytes();
      server.listen((req) async {
        if (req.uri.path == '/index.m3u8') {
          req.response.write(
            '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:1,\nsegment\n#EXT-X-ENDLIST\n',
          );
        } else {
          req.response.statusCode = 206;
          final claimed = segment.length * 2;
          req.response.headers.set(
            'content-range',
            'bytes 0-${claimed - 1}/$claimed',
          );
          req.response.bufferOutput = false;
          req.response.add(segment);
          await req.response.flush();
        }
        await req.response.close();
      });
      await expectLater(
        HttpOverrides.runWithHttpOverrides(
          () => DirectMediaDownload().prepare(
            store,
            Uri.http('127.0.0.1:${server.port}', '/index.m3u8'),
            video: false,
            onProgress: (_, _) {},
          ),
          _RealHttp(),
        ),
        throwsFormatException,
      );
      expect(await root.list().toList(), isEmpty);
    },
  );

  for (final (video, silent) in [(false, false), (true, false), (true, true)]) {
    test(
      'download finite clear ${silent
          ? 'video-only'
          : video
          ? 'fMP4 video'
          : 'TS audio'} and play from local-only relay',
      () async {
        final root = await Directory.systemTemp.createTemp('offline-hls-');
        addTearDown(() => root.delete(recursive: true));
        final store = LocalTrackStore(root);
        final fixture = Directory(
          'test/fixtures/local_hls_${silent
              ? 'video_only'
              : video
              ? 'fmp4'
              : 'ts'}',
        );
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final downloaded = <String>[];
        server.listen((req) async {
          final name = req.uri.pathSegments.last;
          downloaded.add(name);
          if (name == 'master.m3u8') {
            req.response.headers.contentType = ContentType(
              'application',
              'vnd.apple.mpegurl',
            );
            req.response.write(
              '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=64000${video ? ',RESOLUTION=160x120' : ''}\nindex.m3u8?token=test-secret\n',
            );
          } else {
            final file = File('${fixture.path}/$name');
            if (await file.exists()) {
              req.response.contentLength = await file.length();
              await req.response.addStream(file.openRead());
            } else {
              req.response.statusCode = 404;
            }
          }
          await req.response.close();
        });
        addTearDown(() => server.close(force: true));
        final progress = <(int, int)>[];
        final draft = await HttpOverrides.runWithHttpOverrides(
          () => DirectMediaDownload().prepare(
            store,
            Uri.http('127.0.0.1:${server.port}', '/master.m3u8', {
              'token': 'test-secret',
            }),
            video: video,
            onProgress: (_, _) {},
            onChunks: (done, total) => progress.add((done, total)),
          ),
          _RealHttp(),
        );
        final ref = draft.item.links[localTrackProvider]!;
        await store.commit(draft);
        await draft.dispose();
        await server.close(force: true);
        final local = (await store.mediaFor(ref))!;
        final manifest = await local.readAsString();
        expect(manifest, isNot(contains('http')));
        expect(manifest, isNot(contains('test-secret')));
        expect(offlineHlsFiles(manifest), isNotEmpty);
        expect(progress.last.$1, progress.last.$2);
        expect(downloaded.first, 'master.m3u8');
        expect(downloaded, contains('index.m3u8'));
        final container = ProviderContainer(
          overrides: [localTrackStoreProvider.overrideWith((_) async => store)],
        );
        addTearDown(container.dispose);
        final resolved = await container.read(playbackResolverProvider)(
          PlaybackSource(localTrackProvider, ref),
        );
        expect(resolved.formats.single.isHls, isTrue);
        expect(
          resolved.formats.single.kind,
          silent
              ? MediaFormatKind.video
              : video
              ? MediaFormatKind.combined
              : MediaFormatKind.audio,
        );
        final relay = await LocalPlaybackHttpSession.start(local);
        addTearDown(relay.close);
        final client = HttpOverrides.runWithHttpOverrides(
          HttpClient.new,
          _RealHttp(),
        );
        addTearDown(() => client.close(force: true));
        final response = await (await client.getUrl(relay.playerUrl)).close();
        expect(response.statusCode, 200);
        final text = await utf8.decoder.bind(response).join();
        expect(text, manifest);
        for (final name in offlineHlsFiles(manifest)) {
          final response = await (await client.getUrl(
            relay.playerUrl.resolve(name),
          )).close();
          expect(response.statusCode, 200);
          final bytes = await response.expand((c) => c).toList();
          expect(bytes, await File('${local.parent.path}/$name').readAsBytes());
        }
        final bad = await (await client.getUrl(
          relay.playerUrl.resolve('tags.json'),
        )).close();
        expect(bad.statusCode, 404);
        await bad.drain<void>();
      },
    );
  }

  test(
    'master with a separate audio group saves both playlists and all chunks',
    () async {
      final root = await Directory.systemTemp.createTemp('offline-hls-group-');
      addTearDown(() => root.delete(recursive: true));
      final store = LocalTrackStore(root);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        final parts = req.uri.pathSegments;
        if (parts.length == 1) {
          req.response.write(
            '#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Audio",DEFAULT=YES,URI="audio/index.m3u8"\n#EXT-X-STREAM-INF:BANDWIDTH=120000,RESOLUTION=160x120,AUDIO="a"\nvideo/index.m3u8\n',
          );
        } else {
          final dir = parts.first == 'audio'
              ? 'local_hls_ts'
              : 'local_hls_video_only';
          final file = File('test/fixtures/$dir/${parts.last}');
          if (await file.exists()) {
            req.response.contentLength = await file.length();
            await req.response.addStream(file.openRead());
          } else {
            req.response.statusCode = 404;
          }
        }
        await req.response.close();
      });
      final draft = await HttpOverrides.runWithHttpOverrides(
        () => DirectMediaDownload().prepare(
          store,
          Uri.http('127.0.0.1:${server.port}', '/master.m3u8'),
          video: true,
          onProgress: (_, _) {},
        ),
        _RealHttp(),
      );
      await store.commit(draft);
      await draft.dispose();
      await server.close(force: true);
      final manifest = (await store.mediaFor(
        draft.item.links[localTrackProvider]!,
      ))!;
      final resources = await offlineHlsBundleFiles(manifest);
      expect(
        resources,
        containsAll(['rendition-audio.m3u8', 'rendition-video.m3u8']),
      );
      expect(resources.where((n) => n.endsWith('.ts')), isNotEmpty);
      expect(resources.where((n) => n.endsWith('.m4s')), isNotEmpty);
      final relay = await LocalPlaybackHttpSession.start(manifest);
      addTearDown(relay.close);
      final client = HttpOverrides.runWithHttpOverrides(
        HttpClient.new,
        _RealHttp(),
      );
      addTearDown(() => client.close(force: true));
      for (final name in resources) {
        final response = await (await client.getUrl(
          relay.playerUrl.resolve(name),
        )).close();
        expect(response.statusCode, 200);
        expect(
          await response.expand((c) => c).toList(),
          await File('${manifest.parent.path}/$name').readAsBytes(),
        );
      }
    },
  );

  test(
    'byte-range HLS stores separate chunks, no range or upstream URL retained',
    () async {
      final root = await Directory.systemTemp.createTemp('offline-hls-range-');
      addTearDown(() => root.delete(recursive: true));
      final store = LocalTrackStore(root);
      final first = await File(
        'test/fixtures/local_hls_ts/segment0.ts',
      ).readAsBytes();
      final second = await File(
        'test/fixtures/local_hls_ts/segment1.ts',
      ).readAsBytes();
      final all = [...first, ...second];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path.endsWith('m3u8')) {
          req.response.write(
            '#EXTM3U\n#EXT-X-VERSION:4\n#EXT-X-TARGETDURATION:2\n#EXTINF:1.02,\n#EXT-X-BYTERANGE:${first.length}@0\nchunk.ts\n#EXTINF:1.00,\n#EXT-X-BYTERANGE:${second.length}\nchunk.ts\n#EXT-X-ENDLIST\n',
          );
        } else {
          final span = RegExp(
            r'bytes=(\d+)-(\d+)',
          ).firstMatch(req.headers.value('range')!)!;
          final lo = int.parse(span[1]!), hi = int.parse(span[2]!);
          req.response.statusCode = 206;
          req.response.headers.set(
            'content-range',
            'bytes $lo-$hi/${all.length}',
          );
          req.response.add(all.sublist(lo, hi + 1));
        }
        await req.response.close();
      });
      final draft = await HttpOverrides.runWithHttpOverrides(
        () => DirectMediaDownload().prepare(
          store,
          Uri.http('127.0.0.1:${server.port}', '/index.m3u8'),
          video: false,
          onProgress: (_, _) {},
        ),
        _RealHttp(),
      );
      await store.commit(draft);
      await draft.dispose();
      final file = (await store.mediaFor(
        draft.item.links[localTrackProvider]!,
      ))!;
      final manifest = await file.readAsString();
      expect(manifest, isNot(contains('BYTERANGE')));
      expect(offlineHlsFiles(manifest), hasLength(2));
      final chunks = offlineHlsFiles(manifest).toList();
      expect(
        await File('${file.parent.path}/${chunks[0]}').readAsBytes(),
        first,
      );
      expect(
        await File('${file.parent.path}/${chunks[1]}').readAsBytes(),
        second,
      );
    },
  );

  for (final type in ['encrypted', 'live']) {
    test(
      'rejects $type playlist without fetching keys or publishing files',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'offline-hls-reject-',
        );
        addTearDown(() => root.delete(recursive: true));
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final requests = <String>[];
        server.listen((req) async {
          requests.add(req.uri.path);
          req.response.write(
            '#EXTM3U\n#EXT-X-TARGETDURATION:2\n${type == 'encrypted' ? '#EXT-X-KEY:METHOD=AES-128,URI="key"\n' : ''}#EXTINF:2,\nsegment.ts\n${type == 'encrypted' ? '#EXT-X-ENDLIST\n' : ''}',
          );
          await req.response.close();
        });
        await expectLater(
          HttpOverrides.runWithHttpOverrides(
            () => DirectMediaDownload().prepare(
              LocalTrackStore(root),
              Uri.http('127.0.0.1:${server.port}', '/index.m3u8'),
              video: false,
              onProgress: (_, _) {},
            ),
            _RealHttp(),
          ),
          throwsA(isA<FormatException>()),
        );
        expect(requests, ['/index.m3u8']);
        expect(await root.list().isEmpty, isTrue);
      },
    );
  }

  test(
    'two unknown HLS renditions retain distinct safe identifiers and slots',
    () {
      final media = ExtractedMedia.fromJson({
        'formats': [
          for (final id in ['91', '92'])
            {
              'format_id': id,
              'url': 'https://example.test/$id.m3u8',
              'protocol': 'm3u8_native',
              'resolution': 'audio only',
              'vcodec': 'none',
            },
        ],
      }, extractedAt: DateTime.now().toUtc());
      final quality = playbackVariants(
        media,
        DateTime.now().toUtc(),
        video: false,
      ).map((v) => v.quality).toList();
      expect(quality, hasLength(2));
      expect(quality.map((q) => q.hls), everyElement(isTrue));
      expect(quality.map((q) => q.renditionId).toSet(), {'91', '92'});
      const page = 'https://music.youtube.com/watch?v=abcdefghijk';
      final slots = quality
          .map(
            (q) => AttachmentQualitySlot(
              'YM',
              page,
              'audio',
              q.codec,
              q.bitrate,
              q.height,
              renditionId: q.renditionId,
            ),
          )
          .toList();
      expect(slots.map((s) => s.id).toSet(), hasLength(2));
      expect(
        AttachmentQualitySlot.parse(slots.first.id)?.renditionId,
        slots.first.renditionId,
      );
    },
  );
}
