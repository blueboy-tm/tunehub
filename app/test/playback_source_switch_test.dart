import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extractor.dart';
import 'package:tunehub_app/features/media_extraction/domain/extracted_media.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/application/playback_selection.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';

import 'playback_test.dart' show FakeBackend, FakePolicy, format, media, track, ym, yt, sc, spotify;

class _RejectSeek extends FakeBackend {
  @override
  Future<void> seek(Duration position) async {
    throw StateError('fixture alignment failure');
  }
}

class _RejectOpen extends FakeBackend {
  @override
  Future<void> open(MediaFormat format, {double volume = 100}) async {
    throw StateError('fixture open failure');
  }
}

class _Fixture {
  _Fixture({required List<FakeBackend> players,
      Future<ExtractedMedia> Function(PlaybackSource)? resolve}) {
    var next = 0;
    container = ProviderContainer(overrides: [
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackBackendFactoryProvider.overrideWithValue(() => players[next++]),
      playbackResolverProvider.overrideWithValue((source) async {
        calls.add(source.provider);
        return resolve == null ? media([format('251')]) : await resolve(source);
      }),
    ]);
    controller = container.read(playbackControllerProvider.notifier);
    addTearDown(container.dispose);
  }
  late final ProviderContainer container;
  late final PlaybackController controller;
  final calls = <String>[];
  PlaybackView get view => container.read(playbackControllerProvider);
  Future<void> start({bool third = false}) async {
    await controller.playTrack(track('Recording', {'YM': ym, 'SC': sc,
      if (third) 'Y': yt, 'Spotify': spotify}));
  }
}

void main() {
  test('unknown or different duration does not establish timeline compatibility', () {
    const original = PlaybackSnapshot(duration: Duration(seconds: 180), position: Duration(seconds: 30));
    expect(compatiblePlaybackTimeline(original, const PlaybackSnapshot()), isFalse);
    expect(compatiblePlaybackTimeline(original,
      const PlaybackSnapshot(duration: Duration(seconds: 190))), isFalse);
    expect(compatiblePlaybackTimeline(original,
      const PlaybackSnapshot(duration: Duration(milliseconds: 180500))), isTrue);
  });

  test('committed source stays active until muted replacement aligns', () async {
    final old = FakeBackend(), gate = Completer<void>();
    final replacement = FakeBackend(openGate: gate.future);
    final f = _Fixture(players: [old, replacement]);
    await f.start();
    await f.controller.seek(const Duration(seconds: 45));
    await f.controller.setVolume(42);
    final request = f.view.request;
    final switching = f.controller.switchSource('SC', sc);
    await pumpEventQueue();
    expect(replacement.opens, 1);
    expect(replacement.volume, 0);
    expect(old.snapshot.playing, isTrue);
    expect(f.view.request, same(request));
    gate.complete();
    await switching;
    expect(old.disposed, isTrue);
    expect(f.view.request?.source.provider, 'SC');
    expect(f.view.sourceMode, SourceSelectionMode.manual);
    expect(f.view.snapshot.position, const Duration(seconds: 45));
    expect(replacement.volume, 42);
    expect(replacement.snapshot.playing, isTrue);
    expect(f.calls, ['YM', 'SC']);
    await f.controller.stop();
  });

  test('paused session stays paused after successful switch', () async {
    final old = FakeBackend(), replacement = FakeBackend();
    final f = _Fixture(players: [old, replacement]);
    await f.start();
    await f.controller.seek(const Duration(seconds: 30));
    await f.controller.pause();
    await f.controller.switchSource('SC', sc);
    expect(f.view.snapshot.playing, isFalse);
    expect(f.view.snapshot.position, const Duration(seconds: 30));
    expect(old.disposed, isTrue);
    await f.controller.stop();
  });

  test('failed open and seek leave the old session and position intact', () async {
    final old = FakeBackend(), rejected = _RejectOpen(), unaligned = _RejectSeek();
    final f = _Fixture(players: [old, rejected, unaligned]);
    await f.start();
    await f.controller.seek(const Duration(seconds: 25));
    final request = f.view.request;
    await f.controller.switchSource('SC', sc);
    expect(rejected.disposed, isTrue);
    expect(f.view.sourceIssue, SourceSwitchIssue.unavailable);
    await f.controller.switchSource('SC', sc);
    expect(unaligned.disposed, isTrue);
    expect(f.view.sourceIssue, SourceSwitchIssue.timelineMismatch);
    expect(f.view.request, same(request));
    expect(old.disposed, isFalse);
    expect(old.snapshot.playing, isTrue);
    expect(old.snapshot.position, const Duration(seconds: 25));
    await f.controller.stop();
  });

  test('different duration requires explicit restart', () async {
    final old = FakeBackend();
    FakeBackend different() => FakeBackend(initial: const PlaybackSnapshot(
      ready: true, playing: true, duration: Duration(minutes: 4)));
    final first = different(), second = different();
    final f = _Fixture(players: [old, first, second]);
    await f.start();
    await f.controller.seek(const Duration(seconds: 20));
    await f.controller.switchSource('SC', sc, restart: true);
    expect(f.calls, ['YM']);
    await f.controller.switchSource('SC', sc);
    expect(first.disposed, isTrue);
    expect(f.view.sourceIssue, SourceSwitchIssue.timelineMismatch);
    expect(old.snapshot.playing, isTrue);
    await f.controller.switchSource('SC', sc, restart: true);
    expect(f.view.request?.source.provider, 'SC');
    expect(f.view.snapshot.position, Duration.zero);
    expect(old.disposed, isTrue);
    await f.controller.stop();
  });

  test('latest exact source wins; disabled and unrelated pages never resolve', () async {
    final old = FakeBackend(), gate = Completer<void>();
    final superseded = FakeBackend(openGate: gate.future), latest = FakeBackend();
    final f = _Fixture(players: [old, superseded, latest]);
    await f.start(third: true);
    await f.controller.switchSource('SC', 'https://soundcloud.com/fixture/other');
    await f.controller.switchSource('Spotify', spotify);
    expect(f.calls, ['YM']);
    final first = f.controller.switchSource('SC', sc);
    await pumpEventQueue();
    final second = f.controller.switchSource('Y', yt);
    gate.complete();
    await Future.wait([first, second]);
    expect(superseded.disposed, isTrue);
    expect(f.view.request?.source.provider, 'Y');
    expect(latest.snapshot.playing, isTrue);
    f.container.read(providerPolicyControllerProvider.notifier).setEnabled('SC', false);
    await f.controller.switchSource('SC', sc);
    expect(f.calls, ['YM', 'SC', 'Y']);
    await f.controller.stop();
  });

  test('pause cancels staged source without auto-resume or destroying old backend', () async {
    final old = FakeBackend(), gate = Completer<void>();
    final staged = FakeBackend(openGate: gate.future);
    final f = _Fixture(players: [old, staged]);
    await f.start();
    final switching = f.controller.switchSource('SC', sc);
    await pumpEventQueue();
    final pausing = f.controller.pause();
    gate.complete();
    await Future.wait([switching, pausing]);
    expect(staged.disposed, isTrue);
    expect(old.disposed, isFalse);
    expect(f.view.request?.source.provider, 'YM');
    expect(f.view.snapshot.playing, isFalse);
    expect(f.view.switchingSource, isFalse);
    await f.controller.stop();
  });

  test('policy change cancels the staged replacement and retains the active enabled source', () async {
    final old = FakeBackend(), gate = Completer<void>();
    final staged = FakeBackend(openGate: gate.future);
    final f = _Fixture(players: [old, staged]);
    await f.start();
    final switching = f.controller.switchSource('SC', sc);
    await pumpEventQueue();
    f.container.read(providerPolicyControllerProvider.notifier).setEnabled('SC', false);
    gate.complete();
    await switching;
    expect(staged.disposed, isTrue);
    expect(old.disposed, isFalse);
    expect(old.snapshot.playing, isTrue);
    expect(f.view.request?.source.provider, 'YM');
    expect(f.view.switchingSource, isFalse);
    await f.controller.stop();
  });

  for (final mode in SourceSelectionMode.values) {
    test('transient recovery respects ${mode.name} mode and attempt budget', () async {
      final old = FakeBackend(), alternate = FakeBackend();
      var calls = 0;
      final f = _Fixture(players: [old, alternate], resolve: (_) async {
        if (++calls == 2) throw const ExtractionException('network_timeout');
        return media([format('251')]);
      });
      await f.start();
      f.controller.setSourceMode(mode);
      old.failures.add(PlaybackFailure.transientUpstream);
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 650));
      await pumpEventQueue();
      expect(f.calls, mode == SourceSelectionMode.automatic ? ['YM', 'YM', 'SC'] : ['YM', 'YM']);
      expect(f.view.request?.source.provider, mode == SourceSelectionMode.automatic ? 'SC' : 'YM');
      expect(f.view.switchingSource, isFalse);
      await f.controller.stop();
    });
  }

  test('terminal access error during recovery never crosses provider', () async {
    final old = FakeBackend();
    var calls = 0;
    final f = _Fixture(players: [old], resolve: (_) async {
      if (++calls == 2) throw const ExtractionException('access_denied');
      return media([format('251')]);
    });
    await f.start();
    old.failures.add(PlaybackFailure.transientUpstream);
    await pumpEventQueue();
    await Future<void>.delayed(const Duration(milliseconds: 650));
    expect(f.calls, ['YM', 'YM']);
    expect(f.view.request?.source.provider, 'YM');
    await f.controller.stop();
  });
}
