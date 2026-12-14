import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/media_extraction/domain/extracted_media.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extractor.dart';
import 'package:tunehub_app/features/media_extraction/data/desktop_ytdlp_backend.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_core/tunehub_core.dart';

class Policy extends ProviderPolicyController {
  @override
  ProviderSelection build() => ProviderSelection(active: ['Y']);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  testWidgets('Linux renders video and switches mode and audio quality', (
    tester,
  ) async {
    final media = await Directory.systemTemp.createTemp('tunehub-playback-');
    addTearDown(() => media.delete(recursive: true));
    await _createMediaFixtures(media);
    var extractions = 0;
    const piano = 'https://fixture.example.test/audio.mp3';
    final fixture = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final originRequests = <String>[];
    fixture.listen((request) async {
      final name = request.uri.pathSegments.single;
      originRequests.add(name);
      final bytes = await File('${media.path}/$name').readAsBytes();
      final range = request.headers.value('range');
      final start = range == null
          ? 0
          : int.parse(range.substring(6).split('-').first);
      final response = request.response..headers.set('accept-ranges', 'bytes');
      if (start >= bytes.length) {
        response.statusCode = 416;
      } else {
        response.contentLength = bytes.length - start;
        if (range != null) {
          response
            ..statusCode = 206
            ..headers.set(
              'content-range',
              'bytes $start-${bytes.length - 1}/${bytes.length}',
            );
        }
        response.add(bytes.sublist(start));
      }
      await response.close();
    });
    addTearDown(() => fixture.close(force: true));
    final originalZone = Zone.current;
    final container = ProviderContainer(
      overrides: [
        providerPolicyControllerProvider.overrideWith(Policy.new),
        playbackResolverProvider.overrideWithValue((_) async {
          extractions++;
          return ExtractedMedia.fromJson({
            'formats': [
              {
                'url': piano,
                'format_id': '1',
                'protocol': 'https',
                'vcodec': 'none',
                'acodec': 'mp3',
                'abr': 128,
              },
              {
                'url': 'https://fixture.example.test/audio.wav',
                'format_id': '2',
                'protocol': 'https',
                'vcodec': 'none',
                'acodec': 'pcm_s16le',
                'abr': 700,
              },
              {
                'url': 'https://fixture.example.test/combined.mp4',
                'format_id': '3',
                'height': 720,
                'protocol': 'https',
                'vcodec': 'avc1.4D401F',
                'acodec': 'mp4a.40.2',
              },
              {
                'url': 'https://fixture.example.test/video.mp4',
                'format_id': '4',
                'height': 360,
                'protocol': 'https',
                'vcodec': 'avc1.4D401F',
                'acodec': 'none',
              },
            ],
          }, extractedAt: DateTime.now());
        }),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(playbackControllerProvider.notifier);
    addTearDown(controller.stop);
    PlaybackView view() => container.read(playbackControllerProvider);
    Future<void> until(bool Function() condition, String step) async {
      final elapsed = Stopwatch()..start();
      while (!condition() &&
          view().phase != PlaybackPhase.failed &&
          elapsed.elapsed < const Duration(seconds: 20)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        condition(),
        isTrue,
        reason:
            '$step: phase=${view().phase} error=${view().error} rejected=${view().qualitySwitchFailed}',
      );
    }

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (_, ref, _) {
                final video = ref.watch(playbackVideoControllerProvider);
                return video == null
                    ? const SizedBox.expand()
                    : Video(
                        key: ObjectKey(video),
                        controller: video,
                        controls: NoVideoControls,
                        wakelock: false,
                      );
              },
            ),
          ),
        ),
      ),
    );
    final playbackZone = HttpOverrides.runZoned(
      () => Zone.current,
      createHttpClient: (_) =>
          _FixtureClient(originalZone.run(HttpClient.new), fixture.port),
    );
    unawaited(
      playbackZone.run(
        () => controller.playTrack(
          MusicItem(
            kind: MusicKind.track,
            name: 'Native media fixture',
            links: {'Y': 'https://www.youtube.com/watch?v=abcdefghijk'},
          ),
        ),
      ),
    );
    await until(
      () =>
          view().phase == PlaybackPhase.active &&
          view().snapshot.position.inMilliseconds > 550,
      'initial audio',
    );
    expect(view().quality?.mode, PlaybackMode.audio);
    await controller.setVolume(25);
    await controller.toggle();
    expect(view().snapshot.playing, isFalse);
    final position = view().snapshot.position;
    unawaited(
      playbackZone.run(
        () => controller.switchQuality(
          view().qualities.firstWhere((q) => q.codec == 'MP3'),
        ),
      ),
    );
    await until(
      () => !view().switchingQuality && view().quality?.codec == 'MP3',
      'audio quality switch',
    );
    expect(view().snapshot.playing, isFalse);
    expect(
      (view().snapshot.position - position).inMilliseconds.abs(),
      lessThan(500),
    );
    expect(view().volume, 25);

    unawaited(
      playbackZone.run(
        () => controller.switchQuality(
          view().qualities.firstWhere((q) => q.height == 720),
        ),
      ),
    );
    await until(
      () =>
          !view().switchingQuality &&
          view().quality?.mode == PlaybackMode.video,
      'combined video',
    );
    final surface = container.read(playbackVideoControllerProvider)!;
    await until(
      () => surface.rect.value?.width != null && surface.rect.value!.width > 0,
      'combined texture',
    );
    expect(find.byType(Video), findsOneWidget);
    expect(view().snapshot.playing, isFalse);

    unawaited(
      playbackZone.run(
        () => controller.switchQuality(
          view().qualities.firstWhere((q) => q.height == 360),
        ),
      ),
    );
    await until(
      () => !view().switchingQuality && view().quality?.height == 360,
      'split video/audio',
    );
    expect(view().snapshot.ready, isTrue);
    expect(
      originRequests,
      containsAll(['audio.wav', 'audio.mp3', 'combined.mp4', 'video.mp4']),
    );
    expect(extractions, 1);
    expect(view().volume, 25);
    debugPrint(
      'Native video textures, split-stream audio, and paused quality switching verified.',
    );
    await controller.stop();
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !Platform.isLinux);
  const liveRuntime = String.fromEnvironment('PLAYBACK_YTDLP_RUNTIME');
  testWidgets('live YouTube recording plays video through the production relay', (
    tester,
  ) async {
    final extractor = MediaExtractor(
      backend: DesktopYtDlpBackend(runtimeDirectory: Directory(liveRuntime)),
      providerEnabled: (provider) => provider == 'Y',
      policyGeneration: () => 0,
    );
    final container = ProviderContainer(
      overrides: [
        providerPolicyControllerProvider.overrideWith(Policy.new),
        playbackResolverProvider.overrideWithValue(
          (source) =>
              extractor.extractUrl(source.url, provider: source.provider),
        ),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(playbackControllerProvider.notifier);
    addTearDown(controller.stop);
    PlaybackView view() => container.read(playbackControllerProvider);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (_, ref, _) {
                final texture = ref.watch(playbackVideoControllerProvider);
                return texture == null
                    ? const SizedBox.expand()
                    : Video(
                        key: ObjectKey(texture),
                        controller: texture,
                        controls: NoVideoControls,
                        wakelock: false,
                      );
              },
            ),
          ),
        ),
      ),
    );
    Future<void> until(bool Function() condition, String stage) async {
      final elapsed = Stopwatch()..start();
      while (!condition() &&
          !view().qualitySwitchFailed &&
          view().phase != PlaybackPhase.failed &&
          elapsed.elapsed < const Duration(seconds: 25)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        condition(),
        isTrue,
        reason:
            '$stage: phase=${view().phase} error=${view().error} rejected=${view().qualitySwitchFailed}',
      );
    }

    unawaited(
      controller.playTrack(
        MusicItem(
          kind: MusicKind.track,
          name: 'Refigh',
          links: {'Y': 'https://www.youtube.com/watch?v=GGpxw7B6HTk'},
        ),
      ),
    );
    await until(
      () =>
          view().phase == PlaybackPhase.active &&
          view().snapshot.position > const Duration(milliseconds: 500),
      'live direct audio',
    );
    final option = view().qualities.firstWhere(
      (quality) => quality.height == 360,
    );
    unawaited(controller.switchQuality(option));
    await until(
      () =>
          view().quality?.mode == PlaybackMode.video &&
          view().snapshot.playing &&
          find.byType(Video).evaluate().isNotEmpty,
      'live video',
    );
    final texture = container.read(playbackVideoControllerProvider)!;
    await until(() => (texture.rect.value?.width ?? 0) > 1, 'live texture');
    expect(texture.rect.value!.width, greaterThan(1));
    debugPrint(
      'Live YouTube video rendered at ${texture.rect.value!.width.round()} pixels wide.',
    );
    await controller.stop();
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !Platform.isLinux || liveRuntime.isEmpty);
}

Future<void> _createMediaFixtures(Directory directory) async {
  Future<void> encode(List<String> arguments) async {
    final result = await Process.run('ffmpeg', [
      '-nostdin',
      '-hide_banner',
      '-loglevel',
      'error',
      ...arguments,
    ], workingDirectory: directory.path);
    expect(
      result.exitCode,
      0,
      reason: 'ffmpeg fixture generation: ${result.stderr}',
    );
  }

  await encode([
    '-f',
    'lavfi',
    '-i',
    'testsrc2=size=320x180:rate=15:duration=8',
    '-f',
    'lavfi',
    '-i',
    'sine=frequency=440:sample_rate=44100:duration=8',
    '-c:v',
    'libx264',
    '-c:a',
    'aac',
    '-movflags',
    '+faststart',
    'combined.mp4',
  ]);
  await encode([
    '-i',
    'combined.mp4',
    '-map',
    '0:v:0',
    '-c',
    'copy',
    '-movflags',
    '+faststart',
    'video.mp4',
  ]);
  await encode(['-i', 'combined.mp4', '-map', '0:a:0', 'audio.wav']);
  await encode(['-i', 'audio.wav', '-b:a', '96k', 'audio.mp3']);
}

class _FixtureClient implements HttpClient {
  _FixtureClient(this._client, this.port);
  final HttpClient _client;
  final int port;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    if (url.host != 'fixture.example.test') {
      throw StateError('Unexpected fixture host');
    }
    return _client.openUrl(method, Uri.http('127.0.0.1:$port', url.path));
  }

  @override
  set connectionFactory(
    Future<ConnectionTask<Socket>> Function(Uri, String?, int?)? _,
  ) {}
  @override
  set findProxy(String Function(Uri)? value) => _client.findProxy = value;
  @override
  set connectionTimeout(Duration? value) => _client.connectionTimeout = value;
  @override
  set maxConnectionsPerHost(int? value) =>
      _client.maxConnectionsPerHost = value;
  @override
  void close({bool force = false}) => _client.close(force: force);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
