import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/app/tunehub_app.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/media_extraction/domain/extracted_media.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/application/playback_selection.dart';
import 'package:tunehub_app/features/playback/application/quality_preferences.dart';
import 'package:tunehub_app/features/playback/domain/quality_policy.dart';
import 'package:tunehub_app/features/settings/data/settings_storage.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/playback/presentation/mini_player.dart';
import 'package:tunehub_app/features/playback/presentation/player_sheets.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_core/tunehub_core.dart';

final _now = DateTime.utc(2026, 12, 14);

Map<String, Object> _format(
  String id, {
  String audio = 'opus',
  String video = 'none',
  int? rate,
  int? height,
  bool drm = false,
  String protocol = 'https',
  int? expiration,
}) => {
  'format_id': id,
  'url':
      'https://media.example.test/$id${expiration == null ? '' : '?expire=$expiration'}',
  'acodec': audio,
  'vcodec': video,
  'protocol': protocol,
  'has_drm': drm,
  'abr': ?rate,
  'height': ?height,
};

ExtractedMedia _media(List<Map<String, Object>> formats) =>
    ExtractedMedia.fromJson({'formats': formats}, extractedAt: _now);

class _Policy extends ProviderPolicyController {
  @override
  ProviderSelection build() => ProviderSelection(active: ['Y']);
}

class _Player implements VideoRenderingBackend {
  final renderChanges = <bool>[];
  @override
  Future<void> setVideoRendering(bool visible) async =>
      renderChanges.add(visible);
  final _updates = StreamController<PlaybackSnapshot>.broadcast();
  final _errors = StreamController<PlaybackFailure>.broadcast();
  @override
  Stream<PlaybackSnapshot> get updates => _updates.stream;
  @override
  Stream<PlaybackFailure> get errors => _errors.stream;
  @override
  PlaybackSnapshot snapshot = const PlaybackSnapshot();
  Duration position = Duration.zero;
  bool playing = false;
  double volume = 100;
  bool disposed = false;
  MediaFormat? video;
  MediaFormat? audio;
  MediaFormat? format;
  final bool refuseSeek;
  final Future<void>? openGate;

  _Player({this.refuseSeek = false, this.openGate});

  void _emit() {
    snapshot = PlaybackSnapshot(
      position: position,
      duration: const Duration(minutes: 4),
      ready: true,
      playing: playing,
    );
    _updates.add(snapshot);
  }

  @override
  Future<void> open(MediaFormat format, {double volume = 100}) async {
    this.format = format;
    this.volume = volume;
    await openGate;
    playing = true;
    _emit();
  }

  @override
  Future<void> openVideo(
    MediaFormat video, {
    MediaFormat? audio,
    required double volume,
  }) async {
    this.video = video;
    this.audio = audio;
    await open(video, volume: volume);
  }

  @override
  Future<void> setVolume(double volume) async => this.volume = volume;

  @override
  Future<void> play() async {
    playing = true;
    _emit();
  }

  @override
  Future<void> pause() async {
    playing = false;
    _emit();
  }

  @override
  Future<void> seek(Duration time) async {
    if (refuseSeek) throw StateError('fixture seek failure');
    position = time;
    _emit();
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    unawaited(_updates.close());
    unawaited(_errors.close());
  }
}

MusicItem _track() => MusicItem(
  kind: MusicKind.track,
  name: 'Source',
  links: {'Y': 'https://www.youtube.com/watch?v=abcdefghijk'},
);

class _QualityUiController extends PlaybackController {
  static const opus = PlaybackQuality(
    mode: PlaybackMode.audio,
    codec: 'Opus',
    bitrate: 160,
  );
  static const aac = PlaybackQuality(
    mode: PlaybackMode.audio,
    codec: 'AAC',
    bitrate: 100,
  );
  static const video = PlaybackQuality(
    mode: PlaybackMode.video,
    codec: 'H.264',
    height: 720,
  );

  @override
  PlaybackView build() => PlaybackView(
    phase: PlaybackPhase.active,
    request: PlaybackRequest(
      _track(),
      const PlaybackSource('Y', 'https://www.youtube.com/watch?v=abcdefghijk'),
    ),
    snapshot: const PlaybackSnapshot(
      ready: true,
      duration: Duration(minutes: 4),
    ),
    qualities: const [opus, aac, video],
    quality: opus,
  );

  @override
  Uri? extractedLinkForQuality(
    PlaybackRequest request,
    PlaybackQuality quality,
  ) => Uri.https('media.example.test', '/${quality.codec}', {
    'signature': 'fixture',
  });

  @override
  Future<void> switchQuality(
    PlaybackQuality quality, {
    bool restart = false,
  }) async {
    state = state.copyWith(quality: quality);
  }
}

class _GeometryQualityController extends _QualityUiController {
  void publish(PlaybackView view) => state = view;
}

class _PossibleQualityController extends _QualityUiController {
  @override
  PlaybackView build() => PlaybackView(
    phase: PlaybackPhase.active,
    request: PlaybackRequest(
      MusicItem(
        kind: MusicKind.track,
        name: 'Possible version',
        links: {
          'YM': 'https://music.youtube.com/watch?v=abcdefghijk',
          'Y': 'https://www.youtube.com/watch?v=abcdefghijz',
        },
        source: const {'candidate': true},
      ),
      const PlaybackSource(
        'YM',
        'https://music.youtube.com/watch?v=abcdefghijk',
      ),
      possible: true,
    ),
    snapshot: const PlaybackSnapshot(
      ready: true,
      duration: Duration(minutes: 3),
    ),
    qualities: const [_QualityUiController.opus, _QualityUiController.aac],
    quality: _QualityUiController.opus,
  );
}

class _RejectedQualityController extends _QualityUiController {
  bool restarted = false;
  @override
  PlaybackView build() => super.build().copyWith(
    qualitySwitchFailed: true,
    rejectedQuality: _QualityUiController.aac,
  );
  @override
  Future<void> switchQuality(
    PlaybackQuality quality, {
    bool restart = false,
  }) async {
    restarted = restart;
    state = state.copyWith(quality: quality, qualitySwitchFailed: false);
  }
}

class _ScrollableQualityController extends _QualityUiController {
  @override
  PlaybackView build() => super.build().copyWith(
    qualities: [
      _QualityUiController.opus,
      for (var i = 0; i < 18; i++)
        PlaybackQuality(
          mode: PlaybackMode.audio,
          codec: 'AAC',
          bitrate: 80 + i,
        ),
      _QualityUiController.video,
    ],
  );

  void tick() => state = state.copyWith(
    snapshot: const PlaybackSnapshot(
      ready: true,
      position: Duration(seconds: 10),
    ),
  );
}

void main() {
  test(
    'direct qualities with identical rounded metadata retain distinct stable rendition IDs',
    () {
      final options = playbackVariants(
        _media([_format('140a', rate: 128), _format('140b', rate: 128)]),
        _now,
        video: false,
      );
      expect(options, hasLength(2));
      expect(options.map((v) => v.quality.renditionId).toSet(), {
        'direct:140a',
        'direct:140b',
      });
      expect(
        options.every(
          (v) => v.quality.distinguishRendition && v.quality.downloadEligible,
        ),
        isTrue,
      );
    },
  );

  test(
    'device profiles exclude unsupported or excessive video and audio codecs',
    () {
      final media = _media([
        _format('opus', rate: 160),
        _format('dolby', audio: 'ac3', rate: 384),
        _format('unknown', audio: 'unknown', rate: 999),
        _format('h264-720', audio: 'none', video: 'h264', height: 720),
        _format('h264-1080', audio: 'none', video: 'h264', height: 1080),
        _format('vp9-4k', audio: 'none', video: 'vp9', height: 2160),
        _format('vp9-1080', audio: 'none', video: 'vp9', height: 1080),
        _format('av1', audio: 'none', video: 'av1', height: 360),
      ]);
      final mobile = playbackVariants(media, _now, video: true);
      expect(mobile.map((v) => v.format.id), ['opus', 'h264-720']);
      final desktop = playbackVariants(
        media,
        _now,
        video: true,
        profile: DevicePlaybackProfile.desktop,
      );
      expect(
        desktop
            .where((v) => v.quality.mode == PlaybackMode.audio)
            .map((v) => v.format.id),
        containsAll(['opus', 'dolby']),
      );
      expect(
        desktop
            .where((v) => v.quality.mode == PlaybackMode.video)
            .map((v) => v.quality.height),
        [1080, 720],
      );
      expect(desktop.map((v) => v.format.id), isNot(contains('av1')));
      expect(desktop.map((v) => v.format.id), isNot(contains('vp9-4k')));
    },
  );

  test(
    'presets choose real renditions without dropping eligible overrides',
    () {
      final media = _media([
        _format('high', rate: 256),
        _format('balanced', rate: 128),
        _format('saver', rate: 80),
        _format('360', audio: 'none', video: 'h264', height: 360),
        _format('720', audio: 'none', video: 'h264', height: 720),
        _format('1080', audio: 'none', video: 'h264', height: 1080),
      ]);
      for (final (preference, audio, height) in [
        (QualityPreference.best, 'high', 1080),
        (QualityPreference.balanced, 'balanced', 720),
        (QualityPreference.dataSaver, 'saver', 360),
      ]) {
        final variants = playbackVariants(
          media,
          _now,
          video: true,
          profile: DevicePlaybackProfile.desktop,
          preference: preference,
        );
        expect(variants.first.format.id, audio);
        final videos = variants.where(
          (v) => v.quality.mode == PlaybackMode.video,
        );
        expect(videos.first.quality.height, height);
        expect(videos.first.audio?.id, audio);
        expect(variants, hasLength(6));
      }
      final onlyHigh = playbackVariants(
        _media([_format('high', rate: 256), _format('lower', rate: 192)]),
        _now,
        video: false,
        preference: QualityPreference.dataSaver,
      );
      expect(onlyHigh.first.format.id, 'lower');
    },
  );

  test(
    'saved preference selects new tracks; per-track override never persists video or quality',
    () async {
      final settings = SettingsStorage(
        LocalRepository(MemoryIdentityCacheStore()),
      );
      await settings.writeQualityPreference(QualityPreference.dataSaver);
      final players = <_Player>[];
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(_Policy.new),
          playbackQualityStorageProvider.overrideWithValue(settings),
          playbackResolverProvider.overrideWithValue(
            (_) async => _media([
              _format('high', rate: 256),
              _format('saver', rate: 80),
              _format('video', audio: 'none', video: 'h264', height: 720),
            ]),
          ),
          playbackBackendFactoryProvider.overrideWithValue(() {
            final player = _Player();
            players.add(player);
            return player;
          }),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playTrack(_track());
      expect(players.single.format?.id, 'saver');
      final choices = container.read(playbackControllerProvider).qualities;
      await controller.switchQuality(
        choices.firstWhere((q) => q.mode == PlaybackMode.video),
      );
      expect(players.last.video?.id, 'video');
      expect(
        await settings.readQualityPreference(),
        QualityPreference.dataSaver,
      );
      await controller.playTrack(_track());
      expect(players.last.video, isNull);
      expect(players.last.format?.id, 'saver');
      expect(
        await container
            .read(qualityPreferenceProvider.notifier)
            .select(QualityPreference.best),
        isTrue,
      );
      expect(await settings.readQualityPreference(), QualityPreference.best);
      expect(players.last.format?.id, 'saver');
      await controller.playTrack(_track());
      expect(players.last.format?.id, 'high');
      await controller.stop();
    },
  );

  test(
    'video lifecycle retains same backend and honors explicit pause on return',
    () async {
      final players = <_Player>[];
      var extractions = 0;
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(_Policy.new),
          playbackResolverProvider.overrideWithValue((_) async {
            extractions++;
            return _media([
              _format('audio', rate: 128),
              _format('video', audio: 'none', video: 'h264', height: 720),
            ]);
          }),
          playbackBackendFactoryProvider.overrideWithValue(() {
            final player = _Player();
            players.add(player);
            return player;
          }),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playTrack(_track());
      await controller.switchQuality(
        container
            .read(playbackControllerProvider)
            .qualities
            .firstWhere((q) => q.mode == PlaybackMode.video),
      );
      final player = players.last;
      final request = container.read(playbackControllerProvider).request;
      await controller.seek(const Duration(seconds: 35));
      await controller.setVideoForeground(false);
      expect(player.renderChanges, [true, false]);
      expect(player.snapshot.playing, isTrue);
      await controller.seek(const Duration(seconds: 60));
      await controller.setVideoForeground(false);
      expect(player.renderChanges, [true, false]);
      await controller.pause();
      await controller.setVideoForeground(true);
      expect(player.renderChanges, [true, false, true]);
      expect(player.snapshot.playing, isFalse);
      expect(player.snapshot.position, const Duration(seconds: 60));
      expect(container.read(playbackControllerProvider).request, same(request));
      expect(players, hasLength(2));
      expect(extractions, 1);
      await controller.play();
      expect(player.snapshot.playing, isTrue);
      await controller.stop();
    },
  );

  test(
    'system pause during a quality transition retains the old player',
    () async {
      final gate = Completer<void>();
      final original = _Player(), staged = _Player(openGate: gate.future);
      var opens = 0;
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(_Policy.new),
          playbackResolverProvider.overrideWithValue(
            (_) async =>
                _media([_format('high', rate: 160), _format('low', rate: 80)]),
          ),
          playbackBackendFactoryProvider.overrideWithValue(
            () => opens++ == 0 ? original : staged,
          ),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playTrack(_track());
      await controller.seek(const Duration(seconds: 30));
      final request = container.read(playbackControllerProvider).request;
      final switching = controller.switchQuality(
        container.read(playbackControllerProvider).qualities.last,
      );
      await pumpEventQueue();
      final pause = controller.pause();
      gate.complete();
      await Future.wait([switching, pause]);
      final view = container.read(playbackControllerProvider);
      expect(staged.disposed, isTrue);
      expect(original.disposed, isFalse);
      expect(view.request, same(request));
      expect(view.snapshot.playing, isFalse);
      expect(view.snapshot.position, const Duration(seconds: 30));
      expect(view.switchingQuality, isFalse);
      expect(view.qualitySwitchFailed, isFalse);
      await controller.stop();
    },
  );

  test(
    'video selected while backgrounded suppresses rendering on the new backend',
    () async {
      final players = <_Player>[];
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(_Policy.new),
          playbackResolverProvider.overrideWithValue(
            (_) async => _media([
              _format('audio', rate: 128),
              _format('video', audio: 'none', video: 'h264', height: 720),
            ]),
          ),
          playbackBackendFactoryProvider.overrideWithValue(() {
            final player = _Player();
            players.add(player);
            return player;
          }),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playTrack(_track());
      await controller.setVideoForeground(false);
      expect(players.single.renderChanges, isEmpty);
      await controller.switchQuality(
        container
            .read(playbackControllerProvider)
            .qualities
            .firstWhere((q) => q.mode == PlaybackMode.video),
      );
      expect(players.last.renderChanges, [false]);
      expect(players.last.snapshot.playing, isTrue);
      await controller.setVideoForeground(true);
      expect(players.last.renderChanges, [false, true]);
      await controller.stop();
    },
  );

  test(
    'reuses a fresh resolution on replay and invalidates on policy change',
    () async {
      var resolutions = 0;
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(_Policy.new),
          playbackResolverProvider.overrideWithValue((_) async {
            resolutions++;
            return ExtractedMedia.fromJson({
              'formats': [_format('140', rate: 128), _format('251', rate: 160)],
            }, extractedAt: DateTime.now().toUtc());
          }),
          playbackBackendFactoryProvider.overrideWithValue(() => _Player()),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playTrack(_track());
      await controller.stop();
      await controller.playTrack(_track());
      expect(resolutions, 1);
      expect(container.read(playbackControllerProvider).qualities.length, 2);
      container.invalidate(providerPolicyControllerProvider);
      await container.pump();
      await controller.playTrack(_track());
      expect(resolutions, 2);
      await controller.stop();
    },
  );

  test(
    'download prefill returns only the exact resolved quality and never re-extracts',
    () async {
      var resolutions = 0;
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(_Policy.new),
          playbackResolverProvider.overrideWithValue((_) async {
            resolutions++;
            return ExtractedMedia.fromJson({
              'formats': [_format('140', rate: 128), _format('251', rate: 160)],
            }, extractedAt: DateTime.now().toUtc());
          }),
          playbackBackendFactoryProvider.overrideWithValue(_Player.new),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playTrack(_track());
      final view = container.read(playbackControllerProvider);
      final high = view.qualities.singleWhere((q) => q.bitrate == 160);
      final low = view.qualities.singleWhere((q) => q.bitrate == 128);
      expect(
        controller.extractedLinkForQuality(view.request!, high)?.path,
        '/251',
      );
      expect(
        controller.extractedLinkForQuality(view.request!, low)?.path,
        '/140',
      );
      expect(
        controller.extractedLinkForQuality(
          view.request!,
          const PlaybackQuality(mode: PlaybackMode.audio),
        ),
        isNull,
      );
      expect(resolutions, 1);
      await controller.stop();
      expect(controller.extractedLinkForQuality(view.request!, high), isNull);
    },
  );

  testWidgets(
    'Now Playing settings and volume stay anchored during staged switches',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final discovery = Discovery(
        LocalRepository(MemoryIdentityCacheStore()),
        MemoryIdentityCacheStore(),
        [],
      );
      // MusicApp owns and disposes this Discovery.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            discoveryProvider.overrideWithValue(discovery),
            playbackControllerProvider.overrideWith(
              _GeometryQualityController.new,
            ),
          ],
          child: MusicApp(discovery: discovery),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MiniPlayer)),
      );
      final controller =
          container.read(playbackControllerProvider.notifier)
              as _GeometryQualityController;
      final initial = container.read(playbackControllerProvider);
      await tester.tap(find.byTooltip('Open Now Playing'));
      await tester.pumpAndSettle();
      final volume = find.byKey(const Key('now-playing-volume'));
      final source = find.byKey(const Key('open-source-picker'));
      final quality = find.byKey(const Key('open-quality-picker'));
      await tester.ensureVisible(volume);
      await tester.pumpAndSettle();
      final rects = [
        for (final finder in [volume, source, quality]) tester.getRect(finder),
      ];
      final scroll = tester
          .widget<SingleChildScrollView>(
            find.byKey(const PageStorageKey('now-playing-scroll')),
          )
          .controller!
          .position;
      final extent = scroll.maxScrollExtent;
      for (final state in [
        initial.copyWith(
          switchingQuality: true,
          pendingQuality: _QualityUiController.aac,
        ),
        initial.copyWith(qualitySwitchFailed: true),
        initial.copyWith(quality: _QualityUiController.aac),
        initial.copyWith(
          pendingSource: const PlaybackSource(
            'SC',
            'https://soundcloud.com/fixture/source',
          ),
        ),
        initial.copyWith(
          rejectedSource: const PlaybackSource(
            'SC',
            'https://soundcloud.com/fixture/source',
          ),
          sourceIssue: SourceSwitchIssue.unavailable,
        ),
        initial,
      ]) {
        controller.publish(state);
        await tester.pump();
        expect([
          for (final finder in [volume, source, quality])
            tester.getRect(finder),
        ], rects);
        expect(scroll.maxScrollExtent, extent);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Now Playing exposes audio metadata and video resolutions', (
    tester,
  ) async {
    final discovery = Discovery(
      LocalRepository(MemoryIdentityCacheStore()),
      MemoryIdentityCacheStore(),
      [],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          discoveryProvider.overrideWithValue(discovery),
          playbackControllerProvider.overrideWith(_QualityUiController.new),
        ],
        child: MusicApp(discovery: discovery),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MiniPlayer)),
      listen: false,
    );
    await tester.tap(find.byTooltip('Open Now Playing'));
    await tester.pumpAndSettle();
    final picker = find.byKey(const Key('open-quality-picker'));
    await tester.ensureVisible(picker);
    final shortcut = find.byKey(const Key('open-download-quality-picker'));
    expect(shortcut, findsOneWidget);
    await tester.tap(shortcut);
    await tester.pumpAndSettle();
    final downloads = find.descendant(
      of: find.byType(ListTile),
      matching: find.byTooltip('Download from link'),
    );
    expect(downloads, findsNWidgets(3));
    await tester.tap(
      find.descendant(
        of: find.widgetWithText(ListTile, 'Opus · 160 kbps'),
        matching: downloads,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Direct file link'), findsOneWidget);
    expect(find.text('YouTube · Opus · 160 kbps'), findsOneWidget);
    final input = find.byType(TextField);
    expect(
      tester.widget<TextField>(input).controller!.text,
      'https://media.example.test/Opus?signature=fixture',
    );
    await tester.enterText(input, 'https://other.example.test/audio.mp3');
    expect(
      tester.widget<TextField>(input).controller!.text,
      'https://other.example.test/audio.mp3',
    );

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    final opus = find.widgetWithText(ListTile, 'Opus · 160 kbps');
    expect(tester.widget<ListTile>(opus).selected, isTrue);
    final aac = find.widgetWithText(ListTile, 'AAC · 100 kbps');
    await tester.ensureVisible(aac);
    await tester.tap(aac);
    await tester.pumpAndSettle();
    expect(container.read(playbackControllerProvider).quality?.codec, 'AAC');
    expect(tester.widget<ListTile>(aac).selected, isTrue);
    final video = find.widgetWithText(ListTile, '720p · H.264');
    await tester.ensureVisible(video);
    await tester.tap(video);
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(video).selected, isTrue);
    expect(
      container.read(playbackControllerProvider).quality?.mode,
      PlaybackMode.video,
    );
    await tester.tap(find.byKey(const Key('close-player-sheet')));
    await tester.pumpAndSettle();
    final modePicker = find.byKey(const Key('now-playing-mode'));
    await tester.ensureVisible(modePicker);
    expect(tester.widget<SegmentedButton<PlaybackMode>>(modePicker).selected, {
      PlaybackMode.video,
    });
    await tester.tap(
      find.descendant(of: modePicker, matching: find.text('Music')),
    );
    await tester.pumpAndSettle();
    expect(
      container.read(playbackControllerProvider).quality?.mode,
      PlaybackMode.audio,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'unverified playing source shows the download shortcut and each exact quality row',
    (tester) async {
      final discovery = Discovery(
        LocalRepository(MemoryIdentityCacheStore()),
        MemoryIdentityCacheStore(),
        [],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            discoveryProvider.overrideWithValue(discovery),
            playbackControllerProvider.overrideWith(
              _PossibleQualityController.new,
            ),
          ],
          child: MusicApp(discovery: discovery),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open Now Playing'));
      await tester.pumpAndSettle();
      final shortcut = find.byKey(const Key('open-download-quality-picker'));
      await tester.ensureVisible(shortcut);
      expect(shortcut, findsOneWidget);
      await tester.tap(shortcut);
      await tester.pumpAndSettle();
      final downloads = find.descendant(
        of: find.byType(ListTile),
        matching: find.byTooltip('Download from link'),
      );
      expect(downloads, findsNWidgets(2));
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(ListTile, 'Opus · 160 kbps'),
          matching: downloads,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('YouTube Music · Opus · 160 kbps'), findsOneWidget);
      expect(find.textContaining('not a verified match'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'https://media.example.test/Opus?signature=fixture',
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'prefill for an explicitly played unverified source uses its resolved quality only',
    () async {
      var extractions = 0;
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(_Policy.new),
          playbackResolverProvider.overrideWithValue((_) async {
            extractions++;
            return ExtractedMedia.fromJson({
              'formats': [_format('140', rate: 128)],
            }, extractedAt: DateTime.now().toUtc());
          }),
          playbackBackendFactoryProvider.overrideWithValue(_Player.new),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playPossible(
        provider: 'Y',
        id: 'abcdefghijk',
        url: 'https://www.youtube.com/watch?v=abcdefghijk',
        title: 'Candidate',
        artists: const [],
      );
      final view = container.read(playbackControllerProvider);
      expect(view.request!.possible, isTrue);
      expect(
        controller
            .extractedLinkForQuality(view.request!, view.qualities.single)
            ?.path,
        '/140',
      );
      expect(extractions, 1);
    },
  );

  testWidgets(
    'quality mismatch offers an explicit restart without changing source automatically',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(
            _RejectedQualityController.new,
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => openQualityPicker(context),
                  child: const Text('Open picker'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open picker'));
      await tester.pumpAndSettle();
      final restart = find.text('Restart from beginning');
      expect(restart, findsOneWidget);
      await tester.tap(restart);
      await tester.pumpAndSettle();
      expect(
        (container.read(playbackControllerProvider.notifier)
                as _RejectedQualityController)
            .restarted,
        isTrue,
      );
      expect(
        container.read(playbackControllerProvider).quality,
        same(_QualityUiController.aac),
      );
      expect(restart, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'quality sheet on iOS stays put at scroll boundaries and during playback',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 680));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final container = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(
            _ScrollableQualityController.new,
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => openQualityPicker(context),
                  child: const Text('Open picker'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open picker'));
      await tester.pumpAndSettle();
      final scroll = find.byType(SingleChildScrollView);
      final state = tester.state<ScrollableState>(
        find.descendant(of: scroll, matching: find.byType(Scrollable)),
      );
      final title = find.byKey(const Key('close-player-sheet'));
      final titleY = tester.getTopLeft(title).dy;
      final position = state.position;
      expect(position.maxScrollExtent, greaterThan(300));
      final origin = tester.getTopLeft(scroll) + const Offset(110, 150);
      final pullDown = await tester.startGesture(origin);
      await pullDown.moveBy(const Offset(0, 35));
      await pullDown.moveBy(const Offset(0, 110));
      await tester.pump();
      expect(
        position.pixels,
        closeTo(position.minScrollExtent, 0.1),
        reason: 'pulling past the top must not stretch the list',
      );
      expect(tester.getTopLeft(title).dy, closeTo(titleY, 0.1));
      await pullDown.up();
      await tester.pumpAndSettle();

      position.jumpTo(280);
      await tester.pumpAndSettle();
      (container.read(playbackControllerProvider.notifier)
              as _ScrollableQualityController)
          .tick();
      await tester.pump();
      expect(state.position, same(position));
      expect(position.pixels, closeTo(280, 0.1));

      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      final pullUp = await tester.startGesture(origin);
      await pullUp.moveBy(const Offset(0, -35));
      await pullUp.moveBy(const Offset(0, -100));
      await tester.pump();
      expect(position.pixels, closeTo(position.maxScrollExtent, 0.1));
      await pullUp.up();
      await tester.pumpAndSettle();
      expect(title, findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('ranks playable audio and pairs only eligible video renditions', () {
    final media = _media([
      _format('140', audio: 'mp4a.40.2', rate: 128),
      _format('251', rate: 128),
      _format('999', audio: 'unknown', rate: 1000),
      _format('998', drm: true, rate: 1000),
      _format(
        '997',
        rate: 300,
        expiration: _now.millisecondsSinceEpoch ~/ 1000,
      ),
      _format('18', audio: 'mp4a.40.2', video: 'avc1.42001E', height: 360),
      _format('134', audio: 'none', video: 'avc1.4D401E', height: 360),
      _format('136', audio: 'none', video: 'avc1.4D401F', height: 720),
      _format(
        '137',
        audio: 'none',
        video: 'avc1.4D4028',
        height: 1080,
        protocol: 'http_dash_segments',
      ),
    ]);
    final options = playbackVariants(media, _now, video: true);
    expect(options.map((v) => v.format.id), ['251', '140', '136', '18']);
    expect(options[0].quality.codec, 'Opus');
    expect(options[1].quality.bitrate, 128);
    expect(options[2].audio?.id, '251');
    expect(options[3].audio, isNull);
    expect(
      playbackVariants(media, _now, video: false).map((v) => v.quality.mode),
      everyElement(PlaybackMode.audio),
    );
  });

  test(
    'switches audio quality and video with the same extraction and state',
    () async {
      final players = <_Player>[];
      var extractions = 0;
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(_Policy.new),
          playbackResolverProvider.overrideWithValue((_) async {
            extractions++;
            return _media([
              _format('251', rate: 160),
              _format('140', audio: 'aac', rate: 100),
              _format('136', audio: 'none', video: 'avc1.4D401F', height: 720),
            ]);
          }),
          playbackBackendFactoryProvider.overrideWithValue(() {
            final player = _Player();
            players.add(player);
            return player;
          }),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(playbackControllerProvider.notifier);
      PlaybackView view() => container.read(playbackControllerProvider);
      await controller.playTrack(_track());
      expect(players.single.format?.id, '251');
      expect(players.single.video, isNull);
      await controller.setVolume(45);
      await controller.seek(const Duration(seconds: 75));
      await controller.toggle();

      await controller.switchQuality(
        view().qualities.firstWhere((q) => q.codec == 'AAC'),
      );
      expect(players.first.disposed, isTrue);
      expect(view().snapshot.position, const Duration(seconds: 75));
      expect(view().snapshot.playing, isFalse);
      expect(players.last.volume, 45);
      await controller.toggle();
      await controller.switchQuality(
        view().qualities.firstWhere((q) => q.mode == PlaybackMode.video),
      );
      expect(players.last.video?.id, '136');
      expect(players.last.audio?.id, '251');
      expect(view().snapshot.playing, isTrue);
      expect(view().snapshot.position, const Duration(seconds: 75));
      expect(players.last.volume, 45);
      expect(extractions, 1);
      await controller.stop();
    },
  );

  test(
    'failed alignment restores the previous session and playback state',
    () async {
      final original = _Player();
      final rejected = _Player(refuseSeek: true);
      var attempts = 0;
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(_Policy.new),
          playbackResolverProvider.overrideWithValue(
            (_) async => _media([
              _format('251', rate: 160),
              _format('140', audio: 'aac', rate: 100),
            ]),
          ),
          playbackBackendFactoryProvider.overrideWithValue(
            () => attempts++ == 0 ? original : rejected,
          ),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playTrack(_track());
      await controller.seek(const Duration(seconds: 75));
      final before = container.read(playbackControllerProvider);
      await controller.switchQuality(before.qualities.last);
      final after = container.read(playbackControllerProvider);
      expect(original.disposed, isFalse);
      expect(original.playing, isTrue);
      expect(rejected.disposed, isTrue);
      expect(after.quality, same(before.quality));
      expect(after.snapshot.position, before.snapshot.position);
      expect(after.qualitySwitchFailed, isTrue);
      await controller.stop();
    },
  );

  test(
    'refreshes an expiring rendition while retaining the working session',
    () async {
      final players = <_Player>[];
      var extractions = 0;
      final expiration =
          DateTime.now()
              .add(const Duration(seconds: 32))
              .millisecondsSinceEpoch ~/
          1000;
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(_Policy.new),
          playbackResolverProvider.overrideWithValue((_) async {
            extractions++;
            return _media([
              _format('251', rate: 160),
              _format(
                '140',
                audio: 'aac',
                rate: 100,
                expiration: extractions == 1 ? expiration : null,
              ),
            ]);
          }),
          playbackBackendFactoryProvider.overrideWithValue(() {
            final player = _Player();
            players.add(player);
            return player;
          }),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playTrack(_track());
      await controller.seek(const Duration(seconds: 10));
      final aac = container
          .read(playbackControllerProvider)
          .qualities
          .singleWhere((quality) => quality.codec == 'AAC');
      final wait = DateTime.fromMillisecondsSinceEpoch(
        expiration * 1000,
      ).subtract(const Duration(seconds: 30)).difference(DateTime.now());
      await Future<void>.delayed(wait + const Duration(milliseconds: 100));
      await controller.switchQuality(aac);
      expect(extractions, 2);
      expect(players.last.format?.url.hasQuery, isFalse);
      expect(players.last.snapshot.position, const Duration(seconds: 10));
      expect(players.first.disposed, isTrue);
      await controller.stop();
    },
  );
}
