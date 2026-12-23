import 'dart:async';
import 'dart:io';
import 'package:tunehub_app/features/library/application/local_track_attachments.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/library/domain/local_track_attachment.dart';
import 'package:tunehub_app/features/library/domain/local_track_reference.dart';
import 'package:tunehub_app/features/playback/application/background_artwork.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/widgets/music_tiles.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:audio_service/audio_service.dart';
import 'package:tunehub_app/features/playback/application/background_playback.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/app/tunehub_app.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/features/media_extraction/domain/extracted_media.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extractor.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/application/music_queue.dart';
import 'package:tunehub_app/features/playback/application/playback_discovery.dart';
import 'package:tunehub_app/features/playback/application/playback_selection.dart';
import 'package:tunehub_app/features/playback/application/playback_startup_protection.dart';
import 'package:tunehub_app/features/discovery/application/possible_source_view.dart';
import 'package:tunehub_app/features/playback/application/quality_preferences.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/playback/presentation/mini_player.dart';
import 'package:tunehub_app/features/playback/presentation/now_playing_screen.dart';
import 'package:tunehub_app/features/playback/presentation/player_sheets.dart';
import 'package:tunehub_app/features/playback/presentation/queue_sheet.dart';
import 'package:tunehub_core/tunehub_core.dart';

MusicItem track(
  String name,
  Map<String, String> links, {
  Map<String, dynamic> source = const {},
}) =>
    MusicItem(kind: MusicKind.track, name: name, links: links, source: source);
const ym = 'https://music.youtube.com/watch?v=abcdefghijk';
const yt = 'https://www.youtube.com/watch?v=abcdefghijk';
const spotify = 'https://open.spotify.com/track/fixture';
const sc = 'https://soundcloud.com/fixture/track';
final now = DateTime.utc(2026, 12, 14);

Map<String, dynamic> format(
  String id, {
  String protocol = 'https',
  String? url,
  String video = 'none',
  String audio = 'opus',
  int abr = 128,
  Object? drm,
}) => {
  'format_id': id,
  'url': url ?? 'https://media.example.test/$id',
  'protocol': protocol,
  'vcodec': video,
  'acodec': audio,
  'abr': abr,
  'has_drm': ?drm,
};
ExtractedMedia media(List<Map<String, dynamic>> formats) =>
    ExtractedMedia.fromJson({'formats': formats}, extractedAt: now);

const sharedAudio = 'tunehub-local:///aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

class FakeAttachedTracks extends LocalTrackAttachmentController {
  @override
  Future<TrackAttachments> build() async => {
    LibraryReference(MusicKind.track, 'SC', sc).key: sharedAudio,
  };
}

class FakePolicy extends ProviderPolicyController {
  @override
  ProviderSelection build() => ProviderSelection();
  @override
  void setEnabled(String provider, bool enabled) {
    final active = {...state.enabled};
    if (enabled) {
      active.add(provider);
    } else {
      active.remove(provider);
    }
    state = state.update(active: active);
  }
}

class FakeBackend implements PlaybackBackend {
  FakeBackend({
    this.openGate,
    this.initial = const PlaybackSnapshot(
      playing: true,
      ready: true,
      duration: Duration(minutes: 3),
    ),
  });

  final Future<void>? openGate;
  final PlaybackSnapshot initial;
  final snapshots = StreamController<PlaybackSnapshot>.broadcast();
  final failures = StreamController<PlaybackFailure>.broadcast();
  bool disposed = false;
  int opens = 0;
  double volume = 100;
  MediaFormat? openedFormat;
  @override
  PlaybackSnapshot snapshot = const PlaybackSnapshot();
  @override
  Stream<PlaybackSnapshot> get updates => snapshots.stream;
  @override
  Stream<PlaybackFailure> get errors => failures.stream;
  @override
  Future<void> open(MediaFormat format, {double volume = 100}) async {
    opens++;
    openedFormat = format;
    this.volume = volume;
    snapshot = initial;
    await openGate;
  }

  @override
  Future<void> play() async {
    emit(
      PlaybackSnapshot(
        playing: true,
        ready: true,
        position: snapshot.position,
        duration: snapshot.duration,
      ),
    );
  }

  @override
  Future<void> pause() async {
    emit(
      PlaybackSnapshot(
        ready: true,
        position: snapshot.position,
        duration: snapshot.duration,
        completed: snapshot.completed,
      ),
    );
  }

  @override
  Future<void> seek(Duration position) async {
    emit(
      PlaybackSnapshot(
        position: position,
        duration: snapshot.duration,
        playing: snapshot.playing,
        ready: true,
      ),
    );
  }

  void emit(PlaybackSnapshot next) {
    snapshot = next;
    snapshots.add(snapshot);
  }

  @override
  Future<void> setVolume(double volume) async => this.volume = volume;

  @override
  Future<void> dispose() async {
    disposed = true;
    await snapshots.close();
    await failures.close();
  }
}

/// A deterministic delayed metadata stream. The real core proof and shared
/// DetailEntry path are exercised separately in possible_sources_test.
class DelayedPlaybackEntry extends DetailEntry {
  DelayedPlaybackEntry(Discovery session, MusicItem seed, {this.possibleSources = const []}) : super(session, 'fixture', seed);
  @override
  final List<PossibleSourceView> possibleSources;
  final gate = Completer<void>();
  int loads = 0;
  int cancels = 0;
  @override
  MusicItem? get visibleItem => item;
  @override
  bool get hasPendingLoad => loads > 0 && !gate.isCompleted;
  @override
  Future<void> discoverForPlayback({bool retry = false}) {
    loads++;
    return gate.future;
  }
  @override
  void cancelPlaybackDiscovery(Future<void> work) { cancels++; }
  void update(MusicItem next) {
    item = next;
    notifyListeners();
  }
  void finish() {
    if (!gate.isCompleted) gate.complete();
  }
}

class SoundCloudFirstPolicy extends FakePolicy {
  @override
  ProviderSelection build() => ProviderSelection(order: ['SC', 'YM', 'Y', 'Spotify']);
}

class _PossibleFixture implements PossibleSourceView {
  @override
  String get provider => 'Y';
  @override
  String get id => 'zyxwvutsrqp';
  @override
  String get url => 'https://www.youtube.com/watch?v=zyxwvutsrqp';
  @override
  String get title => 'Unverified edition';
  @override
  List<String> get artists => const [];
  @override
  List<Json> get artwork => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeStartupWindow implements PlaybackStartupWindow {
  FakeStartupWindow(this.expired);
  final void Function() expired;
  final _gate = Completer<void>();
  bool ended = false;

  @override
  Future<void> get ready => _gate.future;

  void grant() => _gate.complete();

  @override
  void end() { ended = true; }
}

class FakeStartupProtection implements PlaybackStartupProtection {
  final windows = <FakeStartupWindow>[];

  @override
  FakeStartupWindow begin(void Function() expired) {
    final window = FakeStartupWindow(expired);
    windows.add(window);
    return window;
  }
}

void main() {
  testWidgets('queue displays recommendation loading, limited and empty status', (tester) async {
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), []);
    addTearDown(session.dispose);
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(session),
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
    ]);
    addTearDown(container.dispose);
    final queue = container.read(musicQueueProvider.notifier);
    queue.start([track('Fixture seed', {'SC': sc})], 0, radio: true);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(body: Builder(builder: (context) => TextButton(
          onPressed: () => showMusicQueue(context), child: const Text('Open queue'),
        ))),
      ),
    ));
    await tester.tap(find.text('Open queue'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('queue-autoplay')), findsNothing);
    expect(find.text('Continue with related tracks'), findsOneWidget);
    final q = container.read(musicQueueProvider);
    for (final (status, label) in [
      (QueueRecommendationStatus.loading, 'Finding related tracks…'),
      (QueueRecommendationStatus.limited, 'Limited related tracks available.'),
      (QueueRecommendationStatus.empty, 'No additional eligible recommendations found.'),
      (QueueRecommendationStatus.unavailable, 'Online recommendations temporarily unavailable.'),
    ]) {
      queue.setRecommendationStatus(status, epoch: q.autoplayEpoch, currentId: q.current!.id);
      await tester.pump();
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(container.read(musicQueueProvider).autoplayEpoch, q.autoplayEpoch + 1);
    expect(find.text('Retry'), findsNothing);
  });


  test('iOS cold Play does not acquire a queue-handoff task', () async {
    final startup = FakeStartupProtection();
    final container = ProviderContainer(overrides: [
      playbackStartupProtectionProvider.overrideWithValue(startup),
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((_) async => media([format('251')])),
      playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
    ]);
    addTearDown(container.dispose);
    final controller = container.read(playbackControllerProvider.notifier);
    await controller.playTrack(track('First', {'SC': sc}));
    expect(startup.windows, isEmpty);
    expect(container.read(playbackControllerProvider).snapshot.playing, isTrue);
    await controller.stop();
  });

  test('iOS queue completion retains the audio session during a protected handoff', () async {
    final startup = FakeStartupProtection();
    final players = <FakeBackend>[];
    final calls = <String>[];
    final audioSession = <bool>[];
    final background = BackgroundPlayback(
      activateSession: () async {
        audioSession.add(true);
        return true;
      },
      deactivateSession: () async { audioSession.add(false); },
    );
    final container = ProviderContainer(overrides: [
      playbackStartupProtectionProvider.overrideWithValue(startup),
      backgroundPlaybackProvider.overrideWithValue(background),
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((source) async {
        calls.add(source.provider);
        return media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(() {
        final backend = FakeBackend();
        players.add(backend);
        return backend;
      }),
    ]);
    addTearDown(container.dispose);
    final controller = container.read(playbackControllerProvider.notifier);
    final first = controller.playCollection([
      track('First', {'SC': sc}), track('Next', {'YM': ym}),
    ], 0);
    await first;
    expect(audioSession, [true]);
    expect(startup.windows, isEmpty);
    players.single.emit(const PlaybackSnapshot(ready: true, completed: true));
    await pumpEventQueue();
    expect(startup.windows, hasLength(1));
    expect(calls, ['SC']);
    expect(background.playbackState.value.processingState,
        isNot(AudioProcessingState.idle));
    expect(audioSession, [true]);
    startup.windows.last.grant();
    await pumpEventQueue();
    expect(calls, ['SC', 'YM']);
    expect(container.read(playbackControllerProvider).request?.item.name, 'Next');
    expect(startup.windows.last.ended, isTrue);
    expect(audioSession, [true]);
    players.last.emit(const PlaybackSnapshot(ready: true, completed: true));
    await pumpEventQueue();
    expect(audioSession, [true, false]);
    expect(startup.windows, hasLength(1));
    expect(background.playbackState.value.processingState, AudioProcessingState.idle);
    await controller.stop();
  });

  for (final (startAtFirst, enabled) in [(false, true), (true, true), (false, false)]) {
    test('automatic queue fallback tries possible sources (initial failure: $startAtFirst, enabled: $enabled)', () async {
      final discovery = Discovery(LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), []);
      final candidate = _PossibleFixture();
      final entries = <DelayedPlaybackEntry>[];
      final attempts = <String>[];
      const first = 'https://soundcloud.com/fixture/first';
      const last = 'https://soundcloud.com/fixture/last';
      final container = ProviderContainer(overrides: [
        discoveryProvider.overrideWithValue(discovery),
        providerPolicyControllerProvider.overrideWith(FakePolicy.new),
        playbackDiscoveryEntryProvider.overrideWithValue((seed) {
          final entry = DelayedPlaybackEntry(discovery, seed, possibleSources: [candidate]);
          entries.add(entry);
          entry.finish();
          return entry;
        }),
        playbackResolverProvider.overrideWithValue((source) async {
          attempts.add(source.url);
          if (source.url == sc || source.url == ym) throw const ExtractionException('network_error');
          return media([format('251')]);
        }),
        playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
      ]);
      addTearDown(() {
        container.dispose();
        for (final entry in entries) {
          entry.dispose();
        }
        discovery.dispose();
      });
      expect(await container.read(possibleQueueFallbackProvider.future), isTrue);
      if (!enabled) await container.read(possibleQueueFallbackProvider.notifier).setEnabled(false);
      final controller = container.read(playbackControllerProvider.notifier);
      final ready = Completer<PlaybackRequest>();
      final listener = container.listen(playbackControllerProvider, (_, view) {
        if (view.phase == PlaybackPhase.active && view.request?.source.url != first &&
            !ready.isCompleted) {
          ready.complete(view.request!);
        }
      });
      addTearDown(listener.close);
      await controller.playCollection([
        if (!startAtFirst) track('First', {'SC': first}),
        track('Original', {'YM': ym, 'SC': sc}),
        track('Last', {'SC': last}),
      ], 0);
      if (!startAtFirst) await controller.nextTrack();
      final request = await ready.future.timeout(const Duration(seconds: 3));
      expect(request.possible, enabled);
      expect(attempts, [if (!startAtFirst) first, ym, sc, enabled ? candidate.url : last]);
      expect(request.item.name, enabled ? candidate.title : 'Last');
      expect(container.read(musicQueueProvider).current!.item.links,
          enabled ? {'YM': ym, 'SC': sc} : {'SC': last});
      await controller.stop();
    });
  }


  test('automatic queue bot confirmation moves to the next verified source without retrying the challenge', () async {
    final attempts = <String>[];
    final container = ProviderContainer(overrides: [
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackDiscoveryEntryProvider.overrideWithValue(null),
      playbackResolverProvider.overrideWithValue((source) async {
        attempts.add(source.provider);
        if (source.provider == 'YM') throw const ExtractionException('bot_confirmation');
        return media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
    ]);
    addTearDown(container.dispose);
    final controller = container.read(playbackControllerProvider.notifier);
    final ready = Completer<PlaybackRequest>();
    final listener = container.listen(playbackControllerProvider, (_, view) {
      if (view.phase == PlaybackPhase.active && !ready.isCompleted) ready.complete(view.request!);
    });
    addTearDown(listener.close);
    await controller.playCollection([track('Original', {'YM': ym, 'SC': sc}),
      track('Next', {'SC': 'https://soundcloud.com/fixture/next'})], 0);
    final request = await ready.future.timeout(const Duration(seconds: 3));
    expect(request.source.provider, 'SC');
    expect(attempts, ['YM', 'SC']);
    await controller.stop();
  });


  test('Next during extraction still skips an exhausted queue occurrence', () async {
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()),
        MemoryIdentityCacheStore(), []);
    final extraction = Completer<ExtractedMedia>();
    final extracting = Completer<void>();
    final entries = <DelayedPlaybackEntry>[];
    final calls = <String>[];
    final container = ProviderContainer(overrides: [
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackDiscoveryEntryProvider.overrideWithValue((item) {
        final entry = DelayedPlaybackEntry(session, item)..finish();
        entries.add(entry);
        return entry;
      }),
      playbackResolverProvider.overrideWithValue((source) async {
        calls.add(source.provider);
        if (source.provider == 'SC') {
          extracting.complete();
          return extraction.future;
        }
        return media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
    ]);
    try {
      final controller = container.read(playbackControllerProvider.notifier);
      final first = controller.playCollection([
        track('First', {'SC': sc}),
        track('No playable source', {'Spotify': spotify}),
        track('Last', {'YM': ym}),
      ], 0, playlistId: 5, slotIds: [11, 12, 13]);
      await extracting.future.timeout(const Duration(seconds: 3));
      final next = controller.nextTrack();
      extraction.complete(media([format('251')]));
      await Future.wait([first, next]).timeout(const Duration(seconds: 3));
      expect(container.read(musicQueueProvider).current?.playlistSlot,
          (playlistId: 5, slotId: 13));
      final view = container.read(playbackControllerProvider);
      expect(view.request?.item.name, 'Last');
      expect(view.snapshot.playing, isTrue);
      expect(calls, ['SC', 'YM']);
      await controller.stop();
    } finally {
      if (!extraction.isCompleted) extraction.complete(media([format('251')]));
      container.dispose();
      for (final entry in entries) { entry.dispose(); }
      session.dispose();
    }
  });

  test('in-app Pause cancels pending queue discovery before it can start audio', () async {
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()),
        MemoryIdentityCacheStore(), []);
    final pending = Completer<DelayedPlaybackEntry>();
    final entries = <DelayedPlaybackEntry>[];
    final calls = <String>[];
    final container = ProviderContainer(overrides: [
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackDiscoveryEntryProvider.overrideWithValue((item) {
        final entry = DelayedPlaybackEntry(session, item);
        entries.add(entry);
        if (item.name == 'Next') {
          pending.complete(entry);
        } else {
          entry.finish();
        }
        return entry;
      }),
      playbackResolverProvider.overrideWithValue((source) async {
        calls.add(source.provider);
        return media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
    ]);
    try {
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playCollection([
        track('First', {'SC': sc}),
        track('Next', {'Spotify': spotify}),
        track('Last', {'YM': ym}),
      ], 0);
      final next = controller.nextTrack();
      final entry = await pending.future.timeout(const Duration(seconds: 3));
      expect(container.read(playbackDiscoveryProvider).finding, isTrue);
      await controller.toggle();
      expect(container.read(playbackControllerProvider).snapshot.playing, isFalse);
      entry.update(track('Next', {'Spotify': spotify, 'YM': ym}));
      entry.finish();
      await next.timeout(const Duration(seconds: 3));
      expect(container.read(playbackControllerProvider).snapshot.playing, isFalse);
      expect(calls, ['SC']);
      expect(entry.cancels, 1);
      // A new explicit Next remains usable while the old player is paused.
      await controller.nextTrack();
      expect(container.read(playbackControllerProvider).request?.item.name, 'Last');
      expect(container.read(playbackControllerProvider).snapshot.playing, isTrue);
      expect(calls, ['SC', 'YM']);
      await controller.stop();
    } finally {
      for (final entry in entries) { entry.finish(); }
      container.dispose();
      for (final entry in entries) { entry.dispose(); }
      session.dispose();
    }
  });


  test('queue advance tries verified alternatives and skips an exhausted occurrence', () async {
    final attempts = <String>[];
    const firstUrl = 'https://soundcloud.com/fixture/first';
    const lastUrl = 'https://soundcloud.com/fixture/last';
    final container = ProviderContainer(overrides: [
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((source) async {
        attempts.add(source.url);
        if (source.url == ym || source.url == sc) {
          throw const ExtractionException('network_error');
        }
        return media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
    ]);
    addTearDown(container.dispose);
    final controller = container.read(playbackControllerProvider.notifier);
    await controller.playCollection([
      track('First', {'SC': firstUrl}),
      track('Unavailable', {'YM': ym, 'SC': sc}),
      track('Last', {'SC': lastUrl}),
    ], 0);
    final ready = Completer<void>();
    final listener = container.listen(playbackControllerProvider, (_, view) {
      if (view.phase == PlaybackPhase.active && view.request?.item.name == 'Last' &&
          !ready.isCompleted) {
        ready.complete();
      }
    });
    addTearDown(listener.close);
    await controller.nextTrack();
    await ready.future.timeout(const Duration(seconds: 3));
    expect(attempts, [firstUrl, ym, sc, lastUrl]);
    expect(container.read(musicQueueProvider).current!.item.name, 'Last');
    await controller.stop();
  });


  test('completion advances once, preserving duplicate occurrences and manual priority', () async {
    final players = <FakeBackend>[];
    final container = ProviderContainer(overrides: [
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((_) async => media([format('251')])),
      playbackBackendFactoryProvider.overrideWithValue(() {
        final backend = FakeBackend();
        players.add(backend);
        return backend;
      }),
    ]);
    addTearDown(container.dispose);
    final controller = container.read(playbackControllerProvider.notifier);
    final queue = container.read(musicQueueProvider.notifier);
    final a = track('First', {'SC': sc});
    final manual = track('Manual', {'YM': ym});
    queue.add(manual, next: true);
    final candidate = track('Tentative', {'SC': 'https://soundcloud.com/fixture/tentative'},
      source: const {'candidate': true});
    await controller.playCollection([a, candidate, a], 0, playlistId: 4, slotIds: [11, 13, 12]);
    final first = container.read(musicQueueProvider).current!;
    expect(first.playlistSlot?.slotId, 11);
    final done = Completer<void>();
    final sub = container.listen(playbackControllerProvider, (_, value) {
      if (value.phase == PlaybackPhase.active && value.request?.item.name == 'Manual' &&
          !done.isCompleted) {
        done.complete();
      }
    });
    addTearDown(sub.close);
    const completed = PlaybackSnapshot(ready: true, completed: true, duration: Duration(minutes: 3));
    players.single.emit(completed);
    players.single.emit(completed);
    await done.future.timeout(const Duration(seconds: 1));
    expect(players, hasLength(2));
    expect(container.read(musicQueueProvider).upcoming.map((entry) => entry.playlistSlot?.slotId), [13, 12]);
    await controller.previousTrack();
    expect(container.read(musicQueueProvider).current!.id, first.id);
    await controller.nextTrack();
    await controller.nextTrack();
    expect(container.read(musicQueueProvider).current!.playlistSlot?.slotId, 12);
    await controller.stop();
  });


  test('preview formats are excluded even when higher quality; short tracks remain playable', () {
    final preview = format('hls_aac_160k_preview', audio: 'aac',
        protocol: 'm3u8_native', abr: 160);
    final full = format('hls_mp3_128k', audio: 'mp3',
        protocol: 'm3u8_native', abr: 128);
    final mixed = media([preview, full]);
    expect(mixed.previewOnly, isFalse);
    expect(playbackVariants(mixed, now, video: false).map((v) => v.format.id),
        ['hls_mp3_128k']);
    expect(media([preview]).previewOnly, isTrue);
    expect(selectPlaybackFormat(media([preview]), now), isNull);
    final short = ExtractedMedia.fromJson({
      'duration': 30,
      'formats': [full],
    }, extractedAt: now);
    expect(selectPlaybackFormat(short, now)?.id, 'hls_mp3_128k');
  });

  test('preview-only SoundCloud fails clearly without opening a player', () async {
    final players = <FakeBackend>[];
    final container = ProviderContainer(overrides: [
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((_) async =>
          media([format('hls_aac_160k_preview', audio: 'aac')])),
      playbackBackendFactoryProvider.overrideWithValue(() {
        final player = FakeBackend();
        players.add(player);
        return player;
      }),
    ]);
    addTearDown(container.dispose);
    await container.read(playbackControllerProvider.notifier)
        .playTrack(track('Preview only', {'SC': sc}));
    final view = container.read(playbackControllerProvider);
    expect(view.phase, PlaybackPhase.failed);
    expect(view.error, 'preview_only');
    expect(players.single.opens, 0);
    expect(players.single.disposed, isTrue);
  });

  for (final code in ['preview_only', 'geo_restricted']) {
    test('Automatic may recover from SoundCloud $code, Manual keeps SoundCloud', () async {
      for (final manual in [false, true]) {
        final calls = <String>[];
        final players = <FakeBackend>[];
        final container = ProviderContainer(overrides: [
          providerPolicyControllerProvider.overrideWith(SoundCloudFirstPolicy.new),
          playbackResolverProvider.overrideWithValue((source) async {
            calls.add(source.provider);
            if (source.provider == 'SC' && code == 'geo_restricted') {
              throw ExtractionException(code);
            }
            return media([source.provider == 'SC'
                ? format('hls_aac_160k_preview', audio: 'aac')
                : format('251')]);
          }),
          playbackBackendFactoryProvider.overrideWithValue(() {
            final player = FakeBackend();
            players.add(player);
            return player;
          }),
        ]);
        addTearDown(container.dispose);
        final controller = container.read(playbackControllerProvider.notifier);
        final item = track('Same recording', {'SC': sc, 'YM': ym});
        if (manual) {
          await controller.playVerifiedSource(item, 'SC', sc);
        } else {
          await controller.playTrack(item);
        }
        final view = container.read(playbackControllerProvider);
        expect(calls, manual ? ['SC'] : ['SC', 'YM']);
        expect(players.first.opens, 0);
        expect(players.first.disposed, isTrue);
        expect(view.phase, manual ? PlaybackPhase.failed : PlaybackPhase.active);
        expect(view.request?.source.provider, manual ? 'SC' : 'YM');
        expect(view.error, manual ? code : isNull);
        await controller.stop();
      }
    });
  }

  test('explicit source picker starts only a verified enabled link and sets manual mode', () async {
    final players = <FakeBackend>[];
    final calls = <String>[];
    final container = ProviderContainer(overrides: [
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((source) async {
        calls.add(source.provider);
        return media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(() {
        final player = FakeBackend();
        players.add(player);
        return player;
      }),
    ]);
    addTearDown(container.dispose);
    final controller = container.read(playbackControllerProvider.notifier);
    final seed = track('Selected', {'YM': ym, 'SC': sc, 'Spotify': spotify});
    await controller.playVerifiedSource(seed, 'Spotify', spotify);
    await controller.playVerifiedSource(seed, 'SC', 'https://soundcloud.com/other/track');
    await controller.playVerifiedSource(track('Candidate', {'SC': sc}, source: {'candidate': true}), 'SC', sc);
    expect(calls, isEmpty);
    await controller.playVerifiedSource(seed, 'SC', sc);
    final first = container.read(playbackControllerProvider);
    expect(first.request?.source.provider, 'SC');
    expect(first.sourceMode, SourceSelectionMode.manual);
    expect(calls, ['SC']);
    await controller.seek(const Duration(seconds: 15));
    await controller.playVerifiedSource(seed, 'SC', sc);
    expect(players, hasLength(1));
    expect(container.read(playbackControllerProvider).snapshot.position, const Duration(seconds: 15));
    container.read(providerPolicyControllerProvider.notifier).setEnabled('YM', false);
    await controller.playVerifiedSource(seed, 'YM', ym);
    expect(calls, ['SC']);
    expect(players.single.disposed, isFalse);
    await controller.stop();
  });

  testWidgets('failed current source stays visible while verified alternatives arrive', (tester) async {
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), []);
    addTearDown(session.dispose);
    final seed = track('Fixture recording', {'SC': sc, 'Spotify': spotify});
    final entry = DelayedPlaybackEntry(session, seed);
    addTearDown(entry.dispose);
    final attempts = <String>[];
    final players = <FakeBackend>[];
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(session),
      providerPolicyControllerProvider.overrideWith(SoundCloudFirstPolicy.new),
      playbackDiscoveryEntryProvider.overrideWithValue((_) => entry),
      playbackResolverProvider.overrideWithValue((source) async {
        attempts.add(source.provider);
        if (source.provider == 'SC') throw const ExtractionException('access_denied');
        return media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(() {
        final player = FakeBackend();
        players.add(player);
        return player;
      }),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: container,
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: const NowPlayingScreen(),
      ),
    ));
    final controller = container.read(playbackControllerProvider.notifier);
    await controller.playTrack(seed);
    expect(attempts, ['SC']);
    expect(container.read(playbackDiscoveryProvider).running, isTrue);
    expect(container.read(playbackControllerProvider).phase, PlaybackPhase.failed);
    await tester.pump();
    final picker = find.byKey(const Key('open-source-picker'));
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final failed = find.byKey(const ValueKey(('playable-source', 'SC', sc)));
    expect(tester.widget<ListTile>(failed).selected, isTrue);
    expect(find.descendant(of: failed, matching: find.text('Playback failed')), findsOneWidget);
    expect(find.text('No verified playable options yet.'), findsNothing);

    entry.update(track(seed.name, {...seed.links, 'YM': ym}));
    await tester.pump();
    expect(find.byKey(const ValueKey(('playable-source', 'YM', ym))), findsOneWidget);
    entry.finish();
    await tester.pumpAndSettle();
    // A later Detail resolve updates the open picker after its own work ends.
    entry.update(track(seed.name, {...seed.links, 'YM': ym, 'Y': yt}));
    await tester.pump();
    final alternate = find.byKey(const ValueKey(('playable-source', 'Y', yt)));
    expect(alternate, findsOneWidget);
    expect(attempts, ['SC']);
    await tester.ensureVisible(alternate);
    await tester.tap(alternate);
    await tester.pumpAndSettle();
    expect(attempts, ['SC', 'Y']);
    expect(tester.widget<ListTile>(alternate).selected, isTrue);
    players.last.emit(const PlaybackSnapshot(ready: true, completed: true,
        position: Duration(minutes: 3), duration: Duration(minutes: 3)));
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(alternate).selected, isTrue);
    expect(find.descendant(of: alternate, matching: find.text('Finished')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('source sheet starts the selected provider without detail navigation or speculative resolution', (tester) async {
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), []);
    addTearDown(session.dispose);
    final players = <FakeBackend>[];
    final calls = <String>[];
    final seed = track('Selected recording', {'YM': ym, 'SC': sc, 'Spotify': spotify});
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(session),
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((source) async {
        calls.add(source.provider);
        return media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(() {
        final player = FakeBackend();
        players.add(player);
        return player;
      }),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: container,
      child: MaterialApp(locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(body: Builder(builder: (context) => TextButton(
          key: const Key('open-fixture-picker'),
          onPressed: () => openSourcePicker(context, item: seed),
          child: const Text('Fixture'),
        ))),
      ),
    ));
    await tester.tap(find.byKey(const Key('open-fixture-picker')));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    expect(find.text('Spotify'), findsNothing);
    final scRow = find.widgetWithText(ListTile, 'SoundCloud');
    expect(find.descendant(of: scRow, matching: find.text('Not checked')), findsOneWidget);
    expect(tester.widget<ListTile>(scRow).selected, isFalse);
    await tester.ensureVisible(scRow);
    await tester.tap(scRow);
    await tester.pumpAndSettle();
    expect(calls, ['SC']);
    expect(players.single.opens, 1);
    expect(tester.widget<ListTile>(scRow).selected, isTrue);
    expect(find.descendant(of: scRow, matching: find.text('Current stream')), findsOneWidget);
    container.read(playbackDiscoveryProvider.notifier).publish(
      PlaybackDiscoveryView(item: track('Selected recording', {'Spotify': spotify})),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(scRow).selected, isTrue);
    expect(find.text('No verified playable options yet.'), findsNothing);
    expect(find.text('Spotify'), findsNothing);
    await tester.tap(find.byKey(const Key('close-player-sheet')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('open-fixture-picker')), findsOneWidget);
    expect(players.single.opens, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('narrow RTL and wide player share one session with reduced motion', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), []);
    addTearDown(session.dispose);
    final backend = FakeBackend();
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(session),
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((_) async => media([format('251')])),
      playbackBackendFactoryProvider.overrideWithValue(() => backend),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: container,
      child: MaterialApp(locale: const Locale('fa'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(1.5), disableAnimations: true),
          child: child!,
        ),
        home: Scaffold(body: Builder(builder: (context) => Align(
          alignment: Alignment.bottomCenter,
          child: MiniPlayer(onOpen: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const NowPlayingScreen()))),
        ))),
      ),
    ));
    final controller = container.read(playbackControllerProvider.notifier);
    await controller.playTrack(MusicItem(kind: MusicKind.track,
        name: 'نام بسیار طولانی آهنگ برای بررسی چیدمان راست به چپ و متن بزرگ',
        artists: ['نام هنرمند طولانی'], links: {'SC': sc}));
    await controller.seek(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    final mini = find.byType(MiniPlayer);
    final context = tester.element(mini);
    final l = AppLocalizations.of(context)!;
    expect(Directionality.of(context), TextDirection.rtl);
    expect(tester.widget<AnimatedSwitcher>(find.descendant(of: mini,
        matching: find.byType(AnimatedSwitcher))).duration, Duration.zero);
    expect(tester.widget<LinearProgressIndicator>(find.byKey(const Key('mini-player-progress'))).value,
        closeTo(1 / 6, .001));
    final miniRect = tester.getRect(mini);
    final artworkRect = tester.getRect(find.descendant(of: mini, matching: find.byType(AnimatedSwitcher)));
    for (final snapshot in [
      const PlaybackSnapshot(ready: true, playing: true, buffering: true,
        position: Duration(seconds: 30), duration: Duration(minutes: 3)),
      const PlaybackSnapshot(ready: true, playing: true, position: Duration(seconds: 30)),
      const PlaybackSnapshot(ready: true, playing: true,
        position: Duration(seconds: 30), duration: Duration(minutes: 3)),
    ]) {
      backend.emit(snapshot);
      await tester.pump();
      expect(tester.getRect(mini), miniRect);
      expect(tester.getRect(find.descendant(of: mini, matching: find.byType(AnimatedSwitcher))), artworkRect);
    }
    await tester.tap(find.byTooltip(l.openNowPlaying));
    await tester.pumpAndSettle();
    expect(find.byType(NowPlayingScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    final request = container.read(playbackControllerProvider).request;
    final stage = tester.element(find.byType(Artwork));
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.element(find.byType(Artwork)), same(stage));
    expect(container.read(playbackControllerProvider).request, same(request));
    expect(backend.opens, 1);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(MiniPlayer), findsOneWidget);
    expect(backend.snapshot.position, const Duration(seconds: 30));
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('mini and full player transport use Wave colors and separated targets', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), []);
    addTearDown(session.dispose);
    final backend = FakeBackend();
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(session),
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((_) async => media([format('251')])),
      playbackBackendFactoryProvider.overrideWithValue(() => backend),
    ]);
    addTearDown(container.dispose);
    final theme = Brand.theme(Brightness.dark);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: theme,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(body: Builder(builder: (context) => Align(
          alignment: Alignment.bottomCenter,
          child: MiniPlayer(onOpen: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const NowPlayingScreen()),
          )),
        ))),
      ),
    ));
    await container.read(playbackControllerProvider.notifier).playTrack(
      track('Fixture track', {'SC': sc}),
    );
    await tester.pumpAndSettle();
    final toggle = find.byKey(const Key('playback-toggle'));
    final stop = find.byKey(const Key('playback-stop'));
    final expand = find.byKey(const Key('mini-player-expand'));
    void expectColors() {
      final playStyle = tester.widget<IconButton>(toggle).style!;
      final stopStyle = tester.widget<IconButton>(stop).style!;
      expect(playStyle.backgroundColor!.resolve({}),
          theme.filledButtonTheme.style!.backgroundColor!.resolve({}));
      expect(playStyle.foregroundColor!.resolve({}), Colors.white);
      expect(stopStyle.foregroundColor!.resolve({}), theme.colorScheme.primary);
      expect(stopStyle.shape!.resolve({}), isA<CircleBorder>());
    }
    expectColors();
    expect(tester.getRect(toggle).left - tester.getRect(expand).right,
        greaterThanOrEqualTo(BrandSpace.md));
    expect(tester.getRect(stop).left - tester.getRect(toggle).right,
        greaterThanOrEqualTo(BrandSpace.sm));
    expect(tester.getSize(toggle).width, greaterThanOrEqualTo(48));
    expect(tester.getSize(stop).width, greaterThanOrEqualTo(48));
    await tester.tap(find.byTooltip('Open Now Playing'));
    await tester.pumpAndSettle();
    final playStyle = tester.widget<IconButton>(toggle).style!;
    expect(playStyle.backgroundColor!.resolve({}),
        theme.filledButtonTheme.style!.backgroundColor!.resolve({}));
    expect(playStyle.foregroundColor!.resolve({}), Colors.white);
    expect(tester.getSize(toggle), const Size.square(48));
    expect(tester.getSize(stop).height, greaterThanOrEqualTo(48));
    expect(tester.getRect(stop).top, greaterThanOrEqualTo(tester.getRect(toggle).bottom));
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(backend.snapshot.playing, isFalse);
    expect(backend.opens, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('fullscreen video controls occupy only the bottom strip', (tester) async {
    var toggles = 0;
    var exits = 0;
    Duration? sought;
    const surface = Key('fixture-video-surface');
    await tester.pumpWidget(MaterialApp(
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Scaffold(body: Center(child: SizedBox(
        width: 340,
        height: 240,
        child: Stack(fit: StackFit.expand, children: [
          const ColoredBox(key: surface, color: Colors.green),
          VideoSessionControlOverlay(
            fullscreen: true,
            snapshot: const PlaybackSnapshot(
              ready: true, playing: true, duration: Duration(minutes: 3)),
            canToggle: true,
            canSeek: true,
            onToggle: () => toggles++,
            onSeek: (value) async { sought = value; },
            onFullscreen: () => exits++,
          ),
        ]),
      ))),
    ));
    final bounds = tester.getRect(find.byKey(surface));
    final bar = tester.getRect(find.byKey(const Key('video-fullscreen-control-bar')));
    expect(bar.bottom, bounds.bottom);
    expect(bar.height, 56);
    expect(bar.top, greaterThan(bounds.center.dy));
    final seek = tester.widget<Slider>(find.byType(Slider));
    seek.onChanged!(12000);
    seek.onChangeEnd!(12000);
    await tester.pump();
    expect(sought, const Duration(seconds: 12));
    await tester.tap(find.byTooltip('Pause'));
    await tester.tap(find.byTooltip(AppLocalizations.of(
        tester.element(find.byType(VideoSessionControlOverlay)))!.exitVideoFullscreen));
    expect(toggles, 1);
    expect(exits, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('iOS Now Playing retains bottom offset during playback updates', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), []);
    addTearDown(session.dispose);
    final backend = FakeBackend();
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(session),
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((_) async => media([format('251')])),
      playbackBackendFactoryProvider.overrideWithValue(() => backend),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: const NowPlayingScreen(),
      ),
    ));
    await container.read(playbackControllerProvider.notifier).playTrack(
      track('A long title for a narrow player viewport', {'SC': sc}),
    );
    await tester.pumpAndSettle();
    final l = AppLocalizations.of(tester.element(find.byType(NowPlayingScreen)))!;
    final transport = find.byKey(const Key('now-playing-transport'));
    final toggle = find.byKey(const Key('playback-toggle'));
    final queue = find.byKey(const Key('now-playing-open-queue'));
    final previous = find.byTooltip(l.queuePrevious);
    final next = find.byTooltip(l.queueNext);
    final shuffle = find.byTooltip(l.queueShuffle);
    final repeat = find.byTooltip(l.queueRepeatOff);
    for (final button in [previous, toggle, next, shuffle, repeat]) {
      expect(find.descendant(of: transport, matching: button), findsOneWidget);
      expect(tester.getSize(button), const Size.square(48));
      expect(tester.getCenter(button).dy, tester.getCenter(toggle).dy);
    }
    expect(tester.getCenter(previous).dx, lessThan(tester.getCenter(toggle).dx));
    expect(tester.getCenter(next).dx, greaterThan(tester.getCenter(toggle).dx));
    expect(queue.hitTestable(), findsOneWidget);
    await tester.tap(repeat);
    await tester.pumpAndSettle();
    expect(container.read(musicQueueProvider).repeat, QueueRepeat.all);
    expect(find.byTooltip(l.queueRepeatAll), findsOneWidget);
    await tester.tap(queue);
    await tester.pumpAndSettle();
    final sheet = find.byKey(const Key('music-queue-sheet'));
    expect(sheet, findsOneWidget);
    expect(find.descendant(of: sheet, matching: find.byTooltip(l.queueRepeatAll)), findsOneWidget);
    Navigator.of(tester.element(sheet)).pop();
    await tester.pumpAndSettle();

    final scroll = find.byKey(const PageStorageKey('now-playing-scroll'));
    final widget = tester.widget<SingleChildScrollView>(scroll);
    final position = widget.controller!.position;
    expect(widget.primary, isFalse);
    expect(widget.physics, isA<ClampingScrollPhysics>());
    expect(position.maxScrollExtent, greaterThan(0));
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.dragFrom(tester.getTopLeft(scroll) + const Offset(10, 80),
        const Offset(0, -220));
    await tester.pumpAndSettle();
    expect(position.pixels, closeTo(position.maxScrollExtent, .1));
    final volume = find.byKey(const Key('now-playing-volume'));
    expect(volume.hitTestable(), findsOneWidget);
    await tester.tapAt(tester.getRect(volume).center);
    await tester.pumpAndSettle();
    expect(backend.volume, inInclusiveRange(40, 60));
    backend.emit(const PlaybackSnapshot(
      ready: true, playing: true, position: Duration(seconds: 30),
      duration: Duration(minutes: 3),
    ));
    await tester.pumpAndSettle();
    expect(tester.widget<SingleChildScrollView>(scroll).controller, same(widget.controller));
    expect(position.pixels, closeTo(position.maxScrollExtent, .1));
    final extentBeforeBuffering = position.maxScrollExtent;
    final volumeBeforeBuffering = tester.getRect(volume);
    backend.emit(const PlaybackSnapshot(ready: true, playing: true,
      buffering: true, position: Duration(minutes: 1), duration: Duration(minutes: 3)));
    await tester.pump();
    expect(find.text(l.buffering), findsNothing);
    expect(position.maxScrollExtent, closeTo(extentBeforeBuffering, .1));
    expect(tester.getRect(volume), volumeBeforeBuffering);
    expect(container.read(playbackControllerProvider).snapshot.buffering, isTrue);
    backend.emit(const PlaybackSnapshot(ready: true, playing: true,
      position: Duration(minutes: 1), duration: Duration(minutes: 3)));
    await tester.pumpAndSettle();
    expect(position.maxScrollExtent, closeTo(extentBeforeBuffering, .1));
    expect(tester.getRect(volume), volumeBeforeBuffering);
    expect(backend.opens, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  test('a hybrid track plays locally, keeps prior art and can switch to a discovered source', () async {
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), []);
    final cover = {
      'url': 'https://fixture.invalid/original.jpg',
      'provider': 'SC',
      'entity_url': sc,
    };
    final seed = track('Original', {'SC': sc}, source: {'artwork': {'SC': [cover]}});
    final entry = DelayedPlaybackEntry(session, seed);
    final opened = <FakeBackend>[];
    final calls = <String>[];
    final container = ProviderContainer(overrides: [
      localTrackAttachmentsProvider.overrideWith(FakeAttachedTracks.new),
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackDiscoveryEntryProvider.overrideWithValue((input) {
        expect(input.links, containsPair('SC', sc));
        expect(input.links, isNot(contains(localTrackProvider)));
        return entry;
      }),
      playbackResolverProvider.overrideWithValue((source) async {
        calls.add(source.provider);
        return source.provider == localTrackProvider
            ? ExtractedMedia.localAudio(File('/tmp/fixture.mp3'), extension: 'mp3')
            : media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(() {
        final backend = FakeBackend();
        opened.add(backend);
        return backend;
      }),
    ]);
    try {
      await container.read(localTrackAttachmentsProvider.future);
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playTrack(seed);
      final view = container.read(playbackControllerProvider);
      expect(view.phase, PlaybackPhase.active);
      expect(view.request?.source.provider, localTrackProvider);
      expect(entry.loads, 1);
      expect(entry.gate.isCompleted, isFalse);

      entry.update(track('Unrelated', {'YM': ym}));
      expect(container.read(playbackDiscoveryProvider).item!.links['YM'], isNull);
      entry.update(track('Enriched', {'SC': sc, 'YM': ym}));
      final discovery = container.read(playbackDiscoveryProvider);
      expect(discovery.matches(view.request), isTrue);
      expect(discovery.item!.links, {'SC': sc, 'YM': ym, localTrackProvider: sharedAudio});
      expect(artworkList((discovery.item!.source['artwork'] as Map)['SC']).single['url'], cover['url']);
      expect(calls, [localTrackProvider]);
      expect(opened, hasLength(1));

      await controller.playVerifiedSource(discovery.item!, 'YM', ym);
      final switched = container.read(playbackControllerProvider);
      expect(switched.request?.source.provider, 'YM');
      expect(switched.request?.item.links[localTrackProvider], sharedAudio);
      expect(matchesPlaybackRow(view.request!.item, switched.request), isTrue);
      expect(calls, [localTrackProvider, 'YM']);

      entry.finish();
      await controller.stop();
    } finally {
      entry.finish();
      container.dispose();
      entry.dispose();
      session.dispose();
    }
  });

  test('lock screen keeps online art for a hybrid; standalone never asks online', () async {
    final onlineCover = Uri.file('/tmp/online.jpg');
    final localCover = Uri.file('/tmp/embedded.jpg');
    final source = PlaybackSource(localTrackProvider, sharedAudio);
    final hybrid = PlaybackRequest(track('Hybrid', {'SC': sc, localTrackProvider: sharedAudio}), source);
    final standalone = PlaybackRequest(track('Standalone', {localTrackProvider: sharedAudio}), source);
    expect(await resolvePlaybackArtwork(hybrid, () => true,
      online: (request, _) async {
        expect(request.item.links, {'SC': sc});
        return onlineCover;
      },
      local: (_) async => fail('Should keep already known online artwork'),
    ), onlineCover);
    expect(await resolvePlaybackArtwork(hybrid, () => true,
      online: (_, _) async => null,
      local: (_) async => null,
    ), isNull);
    expect(await resolvePlaybackArtwork(hybrid, () => true,
      online: (_, _) async => null,
      local: (_) async => localCover,
    ), localCover);
    expect(await resolvePlaybackArtwork(standalone, () => true,
      online: (_, _) async => fail('Standalone files never request online art'),
      local: (url) async {
        expect(url, sharedAudio);
        return localCover;
      },
    ), localCover);
  });

  test('known playback is ready before delayed discovery and enrichment never reopens it', () async {
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), []);
    final seed = track('Original', {'SC': sc});
    final entry = DelayedPlaybackEntry(session, seed);
    final backend = FakeBackend();
    final calls = <String>[];
    final container = ProviderContainer(overrides: [
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackDiscoveryEntryProvider.overrideWithValue((_) => entry),
      playbackResolverProvider.overrideWithValue((source) async {
        calls.add(source.provider);
        return media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(() => backend),
    ]);
    try {
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playTrack(seed);
      expect(entry.loads, 1);
      expect(entry.gate.isCompleted, isFalse);
      final request = container.read(playbackControllerProvider).request;
      expect(container.read(playbackControllerProvider).phase, PlaybackPhase.active);
      await controller.seek(const Duration(seconds: 20));
      entry.update(track('Enriched', {'SC': sc, 'YM': ym}));
      expect(container.read(playbackDiscoveryProvider).item?.links['YM'], ym);
      expect(container.read(playbackDiscoveryProvider).availability('YM',
          container.read(playbackControllerProvider)), SourceAvailability.unknown);
      expect(container.read(playbackControllerProvider).request, same(request));
      expect(container.read(playbackControllerProvider).snapshot.position, const Duration(seconds: 20));
      expect(backend.opens, 1);
      expect(calls, ['SC']);
      entry.finish();
      await Future<void>.delayed(Duration.zero);
      expect(container.read(playbackDiscoveryProvider).running, isFalse);
      await controller.stop();
    } finally {
      entry.finish();
      container.dispose();
      entry.dispose();
      session.dispose();
    }
  });

  test('no-known-source starts at first exact publication, not final discovery', () async {
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), []);
    final seed = track('Original', {'Spotify': spotify});
    final entry = DelayedPlaybackEntry(session, seed);
    final backend = FakeBackend();
    final resolved = Completer<void>();
    final calls = <String>[];
    final container = ProviderContainer(overrides: [
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackDiscoveryEntryProvider.overrideWithValue((_) => entry),
      playbackResolverProvider.overrideWithValue((source) async {
        calls.add(source.provider);
        if (!resolved.isCompleted) resolved.complete();
        return media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(() => backend),
    ]);
    try {
      final controller = container.read(playbackControllerProvider.notifier);
      final pending = controller.playTrack(seed);
      expect(container.read(playbackDiscoveryProvider).finding, isTrue);
      await controller.playTrack(seed);
      expect(entry.loads, 1);
      entry.update(track('Wrong edition', {'YM': ym}));
      expect(calls, isEmpty);
      entry.update(track('Original', {'Spotify': spotify, 'YM': ym}));
      await resolved.future;
      expect(entry.gate.isCompleted, isFalse);
      expect(container.read(playbackDiscoveryProvider).finding, isFalse);
      entry.finish();
      await pending;
      expect(calls, ['YM']);
      expect(backend.opens, 1);
      expect(container.read(playbackControllerProvider).phase, PlaybackPhase.active);
      await controller.stop();
    } finally {
      entry.finish();
      container.dispose();
      entry.dispose();
      session.dispose();
    }
  });

  test('cancel, exhausted and disabled-provider results never start obsolete playback', () async {
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), []);
    final seed = track('Original', {'Spotify': spotify});
    final entries = <DelayedPlaybackEntry>[];
    final calls = <String>[];
    final container = ProviderContainer(overrides: [
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackDiscoveryEntryProvider.overrideWithValue((item) {
        final entry = DelayedPlaybackEntry(session, item);
        entries.add(entry);
        return entry;
      }),
      playbackResolverProvider.overrideWithValue((source) async {
        calls.add(source.provider);
        return media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
    ]);
    try {
      final controller = container.read(playbackControllerProvider.notifier);
      final first = controller.playTrack(seed);
      final old = entries.single;
      controller.cancelSourceDiscovery();
      old.update(track('Original', {'Spotify': spotify, 'YM': ym}));
      old.finish();
      await first;
      expect(old.cancels, 1);
      expect(calls, isEmpty);
      final second = controller.playTrack(seed);
      entries.last.finish();
      await second;
      expect(container.read(playbackDiscoveryProvider).exhausted, isTrue);
      expect(container.read(playbackDiscoveryProvider).finding, isFalse);
      final retry = controller.retrySourceDiscovery();
      final latest = entries.last;
      container.read(providerPolicyControllerProvider.notifier).setEnabled('YM', false);
      latest.update(track('Original', {'Spotify': spotify, 'YM': ym}));
      latest.finish();
      await retry;
      expect(calls, isEmpty);
      expect(container.read(playbackDiscoveryProvider).item, isNull);
      expect(container.read(playbackControllerProvider).phase, PlaybackPhase.idle);
      await controller.stop();
    } finally {
      for (final entry in entries) { entry.finish(); }
      container.dispose();
      for (final entry in entries) { entry.dispose(); }
      session.dispose();
    }
  });

  testWidgets('compact search rows identify the exact active source and reuse playback', (tester) async {
    final backend = FakeBackend();
    final discovery = Discovery(LocalRepository(MemoryIdentityCacheStore()),
        MemoryIdentityCacheStore(), []);
    addTearDown(discovery.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        discoveryProvider.overrideWithValue(discovery),
        playbackResolverProvider.overrideWithValue((_) async => media([format('251')])),
        playbackBackendFactoryProvider.overrideWithValue(() => backend),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(body: Column(children: [
          ItemTile(key: const Key('exact-row'), compact: true,
              item: track('Same title', {'SC': sc})),
          ItemTile(key: const Key('other-row'), compact: true,
              item: track('Same title', {'SC': 'https://soundcloud.com/fixture/other'})),
        ])),
      ),
    ));
    final exact = find.byKey(const Key('exact-row'));
    final other = find.byKey(const Key('other-row'));
    Finder row(Finder parent) => find.descendant(of: parent, matching: find.byType(ListTile));
    Finder control(String label) => find.descendant(of: exact, matching: find.byTooltip(label));
    await tester.tap(control('Play Same title'));
    await tester.pumpAndSettle();
    expect(backend.opens, 1);
    expect(tester.widget<ListTile>(row(exact)).selected, isTrue);
    expect(tester.widget<ListTile>(row(other)).selected, isFalse);
    await tester.tap(control('Pause'));
    await tester.pumpAndSettle();
    expect(backend.snapshot.playing, isFalse);
    await tester.tap(control('Play Same title'));
    await tester.pumpAndSettle();
    expect(backend.snapshot.playing, isTrue);
    expect(backend.opens, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  test('late discovery refreshes native artwork without restarting playback', () async {
    final artLoads = <(MusicItem, Completer<Uri?>)>[];
    final handler = BackgroundPlayback(
      activateSession: () async => true,
      deactivateSession: () async {},
      resolveArtwork: (request, current) {
        final result = Completer<Uri?>();
        artLoads.add((request.item, result));
        return result.future;
      },
    );
    final backend = FakeBackend();
    final container = ProviderContainer(overrides: [
      backgroundPlaybackProvider.overrideWithValue(handler),
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((_) async => media([format('251')])),
      playbackBackendFactoryProvider.overrideWithValue(() => backend),
    ]);
    addTearDown(container.dispose);
    final controller = container.read(playbackControllerProvider.notifier);
    final discovery = container.read(playbackDiscoveryProvider.notifier);
    await controller.playTrack(track('Initial title', {'SC': sc}));
    expect(artLoads, hasLength(1));
    final id = handler.mediaItem.value!.id;
    MusicItem artwork(String page, String suffix) => MusicItem(
      kind: MusicKind.track, name: 'Projected title', links: {'SC': page},
      source: {'artwork': {'SC': [
        {'url': 'https://fixture.invalid/$suffix.jpg', 'entity_url': page},
      ]}},
    );
    discovery.publish(PlaybackDiscoveryView(item: artwork(
      'https://soundcloud.com/fixture/unrelated', 'wrong')));
    expect(artLoads, hasLength(1));

    discovery.publish(PlaybackDiscoveryView(item: artwork(sc, 'late')));
    discovery.publish(PlaybackDiscoveryView(item: artwork(sc, 'late'), running: true));
    expect(artLoads, hasLength(2));
    expect(artLoads.last.$1.source['artwork'], isNotNull);
    final fresh = Uri.file('/tmp/fresh.jpg');
    artLoads[1].$2.complete(fresh);
    artLoads[0].$2.complete(Uri.file('/tmp/stale.jpg'));
    await pumpEventQueue();
    expect(handler.mediaItem.value?.artUri, fresh);
    expect(handler.mediaItem.value?.id, id);
    expect(handler.mediaItem.value?.title, 'Initial title');
    expect(backend.opens, 1);

    discovery.publish(PlaybackDiscoveryView(item: artwork(sc, 'better')));
    expect(artLoads, hasLength(3));
    expect(handler.mediaItem.value?.artUri, fresh);
    await controller.stop();
    artLoads[2].$2.complete(Uri.file('/tmp/better.jpg'));
    await pumpEventQueue();
    expect(handler.mediaItem.value, isNull);
  });

  test('system artwork survives duration updates and ignores stale tracks', () async {
    final first = Completer<Uri?>();
    final second = Completer<Uri?>();
    final handler = BackgroundPlayback(
      activateSession: () async => true,
      deactivateSession: () async {},
      resolveArtwork: (request, current) =>
          request.item.name == 'First' ? first.future : second.future,
    );
    final a = PlaybackRequest(track('First', {'SC': sc}), const PlaybackSource('SC', sc));
    final b = PlaybackRequest(track('Second', {'YM': ym}), const PlaybackSource('YM', ym));
    handler.publish(PlaybackView(phase: PlaybackPhase.opening, request: a));
    handler.publish(PlaybackView(phase: PlaybackPhase.active, request: b,
        snapshot: const PlaybackSnapshot(playing: true, ready: true,
            duration: Duration(seconds: 20))));
    first.complete(Uri.file('/tmp/old.jpg'));
    await pumpEventQueue();
    expect(handler.mediaItem.value?.title, 'Second');
    expect(handler.mediaItem.value?.artUri, isNull);
    final art = Uri.file('/tmp/current.jpg');
    second.complete(art);
    await pumpEventQueue();
    expect(handler.mediaItem.value?.artUri, art);
    handler.publish(PlaybackView(phase: PlaybackPhase.active, request: b,
        snapshot: const PlaybackSnapshot(playing: true, ready: true,
            duration: Duration(seconds: 25))));
    expect(handler.mediaItem.value?.duration, const Duration(seconds: 25));
    expect(handler.mediaItem.value?.artUri, art);
    handler.publish(const PlaybackView());
    expect(handler.mediaItem.value, isNull);
  });

  test('policy refresh invalidates pending artwork and rejects remote URIs', () async {
    final pending = <Completer<Uri?>>[];
    final handler = BackgroundPlayback(
      activateSession: () async => true,
      deactivateSession: () async {},
      resolveArtwork: (_, _) {
        final result = Completer<Uri?>();
        pending.add(result);
        return result.future;
      },
    );
    final request = PlaybackRequest(track('Track', {'SC': sc}), const PlaybackSource('SC', sc));
    handler.publish(PlaybackView(phase: PlaybackPhase.active, request: request));
    handler.refreshArtwork();
    expect(pending.length, 2);
    pending[0].complete(Uri.file('/tmp/disabled.jpg'));
    pending[1].complete(Uri.parse('https://example.test/remote.jpg'));
    await pumpEventQueue();
    expect(handler.mediaItem.value?.artUri, isNull);
    handler.refreshArtwork();
    handler.publish(const PlaybackView());
    pending[2].complete(Uri.file('/tmp/late.jpg'));
    await pumpEventQueue();
    expect(handler.mediaItem.value, isNull);
  });

  test('Android release keeps dynamically resolved notification drawables', () {
    final keep = File('android/app/src/main/res/raw/keep_playback_resources.xml')
        .readAsStringSync();
    expect(keep, contains('@drawable/ic_playback_notification'));
    for (final control in [MediaControl.play, MediaControl.pause, MediaControl.stop]) {
      expect(keep, contains('@${control.androidIcon}'));
    }
  });

  test('Android media failure diagnostics are sanitized', () {
    expect(androidMediaFailureKind(PlatformException(
      code: 'native_error',
      message: 'You must specify an icon resource id to build a CustomAction',
    )), 'notification_resource');
    expect(androidMediaFailureKind(PlatformException(
      code: 'native_error',
      message: 'ForegroundServiceStartNotAllowedException',
    )), 'foreground_service');
    expect(androidMediaFailureKind(PlatformException(
      code: 'private https://fixture.invalid/token',
      message: 'private payload',
    )), 'platform');
    expect(androidMediaFailureKind(StateError('private payload')), 'unexpected');
  });

  test('system media controls share the current playback and release focus', () async {
    var activated = 0;
    var deactivated = 0;
    final background = BackgroundPlayback(
      activateSession: () async { activated++; return true; },
      deactivateSession: () async { deactivated++; },
    );
    final backend = FakeBackend();
    final container = ProviderContainer(overrides: [
      backgroundPlaybackProvider.overrideWithValue(background),
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((_) async => media([format('251')])),
      playbackBackendFactoryProvider.overrideWithValue(() => backend),
    ]);
    addTearDown(container.dispose);
    final controller = container.read(playbackControllerProvider.notifier);
    await controller.playTrack(track('Fixture', {'SC': sc}));
    expect(activated, 1);
    expect(background.mediaItem.value?.title, 'Fixture');
    expect(background.mediaItem.value?.id, startsWith('tunehub-session-'));
    expect(background.playbackState.value.playing, isTrue);
    await background.pause();
    await background.pause();
    expect(backend.snapshot.playing, isFalse);
    expect(deactivated, 1);
    await background.seek(const Duration(seconds: 10));
    expect(backend.snapshot.position, const Duration(seconds: 10));
    await background.play();
    await background.play();
    expect(activated, 2);
    expect(backend.opens, 1);
    await background.stop();
    expect(backend.disposed, isTrue);
    expect(deactivated, 2);
    expect(background.playbackState.value.processingState, AudioProcessingState.idle);
    expect(background.mediaItem.value, isNull);
  });

  test('system pause during extraction cancels the pending open', () async {
    final gate = Completer<ExtractedMedia>();
    final background = BackgroundPlayback(
      activateSession: () async => true,
      deactivateSession: () async {},
      keepAndroidPlaybackStarting: true,
    );
    final backend = FakeBackend();
    final container = ProviderContainer(overrides: [
      backgroundPlaybackProvider.overrideWithValue(background),
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((_) => gate.future),
      playbackBackendFactoryProvider.overrideWithValue(() => backend),
    ]);
    addTearDown(container.dispose);
    final controller = container.read(playbackControllerProvider.notifier);
    final pending = controller.playTrack(track('Fixture', {'SC': sc}));
    await pumpEventQueue();
    expect(background.playbackState.value.processingState, AudioProcessingState.loading);
    expect(background.playbackState.value.playing, isTrue);
    expect(background.playbackState.value.controls, contains(MediaControl.pause));
    final paused = background.pause();
    gate.complete(media([format('251')]));
    await Future.wait([pending, paused]);
    expect(backend.opens, 0);
    expect(backend.disposed, isTrue);
    expect(background.playbackState.value.processingState, AudioProcessingState.idle);
    expect(background.playbackState.value.playing, isFalse);
    expect(background.mediaItem.value, isNull);
  });

  test('denied audio focus never opens an audible backend', () async {
    final background = BackgroundPlayback(
      activateSession: () async => false,
      deactivateSession: () async {},
    );
    final backend = FakeBackend();
    final container = ProviderContainer(overrides: [
      backgroundPlaybackProvider.overrideWithValue(background),
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((_) async => media([format('251')])),
      playbackBackendFactoryProvider.overrideWithValue(() => backend),
    ]);
    addTearDown(container.dispose);
    final controller = container.read(playbackControllerProvider.notifier);
    await controller.playTrack(track('Fixture', {'SC': sc}));
    await pumpEventQueue();
    expect(backend.opens, 0);
    expect(backend.disposed, isTrue);
    expect(container.read(playbackControllerProvider).phase, PlaybackPhase.failed);
    expect(background.playbackState.value.processingState, AudioProcessingState.idle);
  });

  test(
    'an obsolete backend cannot publish completion after switching tracks',
    () async {
      final gate = Completer<void>();
      final old = FakeBackend(openGate: gate.future);
      final latest = FakeBackend();
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          playbackResolverProvider.overrideWithValue(
            (_) async => media([format('251')]),
          ),
          playbackBackendFactoryProvider.overrideWithValue(
            () => old.opens == 0 ? old : latest,
          ),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(playbackControllerProvider.notifier);
      final first = controller.playTrack(track('First', {'YM': ym}));
      await pumpEventQueue();
      expect(old.opens, 1);
      final second = controller.playTrack(track('Second', {'SC': sc}));
      final volume = controller.setVolume(25);
      old.emit(
        const PlaybackSnapshot(
          completed: true,
          duration: Duration(seconds: 30),
        ),
      );
      await pumpEventQueue();
      expect(
        container.read(playbackControllerProvider).phase,
        PlaybackPhase.extracting,
      );
      gate.complete();
      await Future.wait([first, second, volume]);
      final view = container.read(playbackControllerProvider);
      expect(view.request?.item.name, 'Second');
      expect(view.phase, PlaybackPhase.active);
      expect(old.disposed, isTrue);
      expect(latest.volume, 25);
      await controller.stop();
    },
  );

  test('opening, buffering and completion track the current backend', () async {
    final backends = <FakeBackend>[];
    final sources = <String>[];
    final container = ProviderContainer(
      overrides: [
        providerPolicyControllerProvider.overrideWith(FakePolicy.new),
        playbackResolverProvider.overrideWithValue((source) async {
          sources.add(source.url);
          return media([format('251')]);
        }),
        playbackBackendFactoryProvider.overrideWithValue(() {
          final backend = FakeBackend(
            initial: const PlaybackSnapshot(playing: true),
          );
          backends.add(backend);
          return backend;
        }),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(playbackControllerProvider.notifier);
    PlaybackView view() => container.read(playbackControllerProvider);
    await controller.playTrack(track('Original', {'YM': ym}));
    expect(view().phase, PlaybackPhase.opening);
    expect(view().canSeek, isFalse);
    await controller.setVolume(42);

    backends.single.emit(
      const PlaybackSnapshot(
        ready: true,
        playing: true,
        buffering: true,
        position: Duration(seconds: 9),
        duration: Duration(seconds: 60),
        buffered: Duration(seconds: 70),
      ),
    );
    await pumpEventQueue();
    expect(view().phase, PlaybackPhase.active);
    expect(view().snapshot.buffering, isTrue);
    expect(view().snapshot.buffered, const Duration(seconds: 60));
    expect(view().canSeek, isTrue);
    await controller.toggle();
    await controller.seek(const Duration(seconds: 12));
    expect(view().snapshot.position, const Duration(seconds: 12));
    expect(view().snapshot.playing, isFalse);
    await controller.toggle();
    expect(view().snapshot.playing, isTrue);

    backends.single.emit(
      const PlaybackSnapshot(
        completed: true,
        playing: true,
        buffering: true,
        position: Duration(seconds: 59),
        duration: Duration(seconds: 60),
      ),
    );
    await pumpEventQueue();
    expect(view().phase, PlaybackPhase.completed);
    expect(view().snapshot.position, const Duration(seconds: 60));
    expect(view().snapshot.playing, isFalse);
    expect(view().snapshot.buffering, isFalse);
    expect(sources, [ym]);

    await controller.toggle();
    expect(sources, [ym, ym]);
    expect(backends.first.disposed, isTrue);
    expect(backends.last.volume, 42);
    expect(view().phase, PlaybackPhase.opening);
    await controller.playTrack(track('New', {'SC': sc}));
    expect(backends.last.volume, 42);
    expect(view().request?.item.name, 'New');
    await controller.stop();
    expect(view().phase, PlaybackPhase.idle);
    expect(view().volume, 42);
    expect(backends.every((backend) => backend.disposed), isTrue);
  });

  testWidgets('Mini Player opens Now Playing with the same session', (
    tester,
  ) async {
    final backend = FakeBackend();
    final repository = LocalRepository(MemoryIdentityCacheStore());
    final discovery = Discovery(repository, MemoryIdentityCacheStore(), []);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          discoveryProvider.overrideWithValue(discovery),
          playbackResolverProvider.overrideWithValue(
            (_) async => media([format('251')]),
          ),
          playbackBackendFactoryProvider.overrideWithValue(() => backend),
        ],
        child: MusicApp(discovery: discovery),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MiniPlayer)),
      listen: false,
    );
    final controller = container.read(playbackControllerProvider.notifier);
    await controller.playTrack(
      MusicItem(
        kind: MusicKind.track,
        name: 'Selected track',
        artists: ['An artist'],
        links: {'SC': sc},
      ),
    );
    await tester.pumpAndSettle();
    // Switching shell destinations and back must not create another backend.
    final rail = tester.widget<NavigationRail>(find.byKey(const Key('shell-rail')));
    rail.onDestinationSelected!(1);
    await tester.pumpAndSettle();
    expect(find.byType(MiniPlayer), findsOneWidget);
    expect(backend.opens, 1);
    tester.widget<NavigationRail>(find.byKey(const Key('shell-rail'))).onDestinationSelected!(0);
    await tester.pumpAndSettle();
    expect(backend.opens, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(backend.snapshot.playing, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(backend.snapshot.playing, isTrue);

    final editable = find.descendant(
      of: find.byKey(const Key('search-field')), matching: find.byType(EditableText),
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(backend.snapshot.playing, isTrue);
    tester.widget<EditableText>(editable).focusNode.unfocus();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Open Now Playing'));
    await tester.pumpAndSettle();

    expect(find.text('Now Playing'), findsOneWidget);
    expect(find.text('Selected track'), findsOneWidget);
    expect(find.text('An artist'), findsOneWidget);
    final currentSource = find.byKey(const Key('now-playing-current-source'));
    expect(find.descendant(of: currentSource, matching: find.text('SoundCloud')),
        findsOneWidget);
    final sourcePicker = find.byKey(const Key('open-source-picker'));
    await tester.ensureVisible(sourcePicker);
    await tester.tap(sourcePicker);
    await tester.pumpAndSettle();
    final sourceRow = find.widgetWithText(ListTile, 'SoundCloud');
    expect(sourceRow, findsOneWidget);
    expect(find.descendant(of: sourceRow, matching: find.text('Current stream')),
        findsOneWidget);
    expect(tester.widget<ListTile>(sourceRow).selected, isTrue);
    await tester.tap(find.byKey(const Key('close-player-sheet')));
    await tester.pumpAndSettle();
    expect(find.byType(Artwork), findsOneWidget);
    expect(find.byType(MiniPlayer), findsNothing);
    expect(backend.opens, 1);

    await tester.ensureVisible(find.byTooltip('Pause'));
    await tester.tap(find.byTooltip('Pause'));
    await tester.pumpAndSettle();
    expect(backend.snapshot.playing, isFalse);
    final sliders = find.byType(Slider);
    final seek = tester.widget<Slider>(sliders.first);
    seek.onChanged!(12000);
    seek.onChangeEnd!(12000);
    tester.widget<Slider>(sliders.last).onChanged!(35);
    await tester.pumpAndSettle();
    expect(backend.snapshot.position, const Duration(seconds: 12));
    expect(backend.volume, 35);
    expect(find.text('35%'), findsOneWidget);

    await tester.ensureVisible(find.byTooltip('Play'));
    await tester.tap(find.byTooltip('Play'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(MiniPlayer), findsOneWidget);
    expect(find.byTooltip('Pause'), findsOneWidget);
    expect(find.text('0:12'), findsOneWidget);
    final progress = tester.widget<LinearProgressIndicator>(find.byKey(const Key('mini-player-progress')));
    expect(progress.value, closeTo(backend.snapshot.position.inMilliseconds /
        backend.snapshot.duration.inMilliseconds, .001));
    expect(backend.opens, 1);
    await tester.tap(find.byTooltip('Stop'));
    await tester.pumpAndSettle();
    expect(
      container.read(playbackControllerProvider).phase,
      PlaybackPhase.idle,
    );
    expect(find.byTooltip('Open Now Playing'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test(
    'a direct YouTube Music 403 tries one audio HLS rendition from the same extraction',
    () async {
      final messages = <String>[];
      final original = debugPrint;
      debugPrint = (message, {wrapWidth}) => messages.add(message ?? '');
      addTearDown(() => debugPrint = original);
      final backends = <FakeBackend>[];
      var extractions = 0;
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          playbackResolverProvider.overrideWithValue((_) async {
            extractions++;
            return media([
              format('251'),
              format('233', protocol: 'm3u8_native'),
              format('234', protocol: 'm3u8_native', drm: true, abr: 256),
            ]);
          }),
          playbackBackendFactoryProvider.overrideWithValue(() {
            final backend = FakeBackend();
            backends.add(backend);
            return backend;
          }),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playTrack(track('A', {'YM': ym}));
      expect(backends.single.openedFormat?.id, '251');
      // Distinguish the original request clock from the fallback attempt.
      await Future<void>.delayed(const Duration(milliseconds: 30));
      backends.single.failures.add(PlaybackFailure.initialFormatForbidden);
      await pumpEventQueue();
      expect(backends.map((b) => b.openedFormat?.id), ['251', '233']);
      expect(backends.first.disposed, isTrue);
      expect(extractions, 1);
      final timing = messages.singleWhere(
        (line) => line.contains('stage=first_ready') &&
            line.contains('fallback=true'),
      );
      final match = RegExp(r'elapsed_ms=(\d+) attempt_ms=(\d+)')
          .firstMatch(timing)!;
      expect(
        int.parse(match[1]!) - int.parse(match[2]!),
        greaterThanOrEqualTo(25),
      );
      expect(
        container.read(playbackControllerProvider).phase,
        PlaybackPhase.active,
      );

      backends.last.failures.add(PlaybackFailure.initialFormatForbidden);
      await pumpEventQueue();
      expect(backends, hasLength(2));
      expect(
        container.read(playbackControllerProvider).phase,
        PlaybackPhase.failed,
      );
    },
  );

  test(
    'reports extraction, format selection and initialization stages',
    () async {
      final messages = <String>[];
      final original = debugPrint;
      debugPrint = (message, {wrapWidth}) => messages.add(message ?? '');
      addTearDown(() => debugPrint = original);
      var calls = 0;
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          playbackResolverProvider.overrideWithValue(
            (_) async => switch (++calls) {
              1 => throw const ExtractionException('network_error'),
              2 => media([format('251', protocol: 'http_dash_segments')]),
              _ => media([format('251')]),
            },
          ),
          playbackBackendFactoryProvider.overrideWithValue(
            () => throw StateError('initialization-secret'),
          ),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(playbackControllerProvider.notifier);
      final item = track('A', {'Y': yt});
      for (final code in ['network_error', 'no_formats', 'playback_failed']) {
        await controller.playTrack(item);
        final view = container.read(playbackControllerProvider);
        expect(view.phase, PlaybackPhase.failed);
        expect(view.error, code);
      }
      final output = messages.join('\n');
      expect(output, contains('extraction failure=network_error'));
      expect(
        output,
        contains('playback.format_selection failure=unsupported_format'),
      );
      expect(
        output,
        contains('player.initialize failure=player_initialization_error'),
      );
      expect(output, isNot(contains('initialization-secret')));
    },
  );

  test(
    'Spotify-only, disabled, invalid hosts and tentative candidates do not auto-play',
    () {
      final policy = ProviderSelection(active: ['Spotify', 'YM']);
      expect(
        selectPlaybackSource(track('A', {'Spotify': spotify}), policy),
        isNull,
      );
      expect(selectPlaybackSource(track('A', {'Y': yt}), policy), isNull);
      expect(
        selectPlaybackSource(
          track('A', {'YM': 'https://bad.example.test/watch'}),
          policy,
        ),
        isNull,
      );
      expect(
        selectPlaybackSource(
          track('A', {'YM': ym}, source: {'candidate': true}),
          policy,
        ),
        isNull,
      );
      expect(
        selectPlaybackSource(
          track(
            'A',
            {'Spotify': spotify},
            source: {
              'alternatives': {
                'YM': [ym],
              },
            },
          ),
          policy,
        ),
        isNull,
      );
    },
  );
  test('primary provider priority is preserved with Spotify skipped', () {
    final item = track('A', {'Spotify': spotify, 'YM': ym, 'SC': sc});
    final policy = ProviderSelection(order: ['Spotify', 'SC', 'YM']);
    expect(selectPlaybackSource(item, policy)?.provider, 'SC');
  });

  test(
    'plays the exact selected SoundCloud upload with unverified credits',
    () async {
      final item = track('Upload', {'SC': sc}, source: {'candidate': true});
      final disabled = ProviderSelection(active: ['YM']);
      expect(selectPlaybackSource(item, disabled), isNull);
      expect(
        selectPlaybackSource(
          track('Upload', {'SC': sc, 'YM': ym}, source: {'candidate': true}),
          ProviderSelection(),
        ),
        isNull,
      );

      final backend = FakeBackend();
      final sources = <PlaybackSource>[];
      final container = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          playbackResolverProvider.overrideWithValue((source) async {
            sources.add(source);
            return media([format('mp3')]);
          }),
          playbackBackendFactoryProvider.overrideWithValue(() => backend),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playTrack(item);
      expect(sources.single.provider, 'SC');
      expect(sources.single.url, sc);
      final view = container.read(playbackControllerProvider);
      expect(view.phase, PlaybackPhase.active);
      expect(view.request?.possible, isTrue);
      expect(item.source['candidate'], isTrue);
      await controller.stop();
    },
  );
  test(
    'audio-only preferred, direct MP3/HLS accepted, unusable formats rejected',
    () {
      final valid = format('hls', protocol: 'm3u8_native', abr: 160);
      expect(
        selectPlaybackFormat(
          media([
            format('video', video: 'avc1', audio: 'none'),
            format('combined', video: 'avc1', abr: 256),
            format('drm', drm: true, abr: 320),
            format(
              'expired',
              url: 'https://media.example.test/a?expire=1',
              abr: 320,
            ),
            format('insecure', url: 'http://media.example.test/a', abr: 320),
            format('dash', protocol: 'http_dash_segments', abr: 320),
            format('mp3', audio: 'mp3'),
            valid,
          ]),
          now,
        )?.id,
        'hls',
      );
      expect(
        selectPlaybackFormat(media([format('mp3', audio: 'mp3')]), now)?.id,
        'mp3',
      );
      expect(
        selectPlaybackFormat(media([format('drm', drm: 'maybe')]), now),
        isNull,
      );
    },
  );
  test(
    'latest tap wins; only one extraction in flight; Spotify makes zero calls',
    () async {
      final started = Completer<void>();
      final first = Completer<ExtractedMedia>();
      final calls = <String>[];
      final backends = <FakeBackend>[];
      final c = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          playbackResolverProvider.overrideWithValue((source) {
            calls.add(source.provider);
            if (source.provider == 'YM') {
              started.complete();
              return first.future;
            }
            return Future.value(media([format('mp3')]));
          }),
          playbackBackendFactoryProvider.overrideWithValue(() {
            final backend = FakeBackend();
            backends.add(backend);
            return backend;
          }),
        ],
      );
      addTearDown(c.dispose);
      final controller = c.read(playbackControllerProvider.notifier);
      await controller.playTrack(track('Spotify only', {'Spotify': spotify}));
      expect(calls, isEmpty);
      expect(backends, isEmpty);
      final a = controller.playTrack(track('A', {'YM': ym}));
      await started.future;
      expect(backends, hasLength(1));
      expect(backends.first.opens, 0);
      final b = controller.playTrack(track('B', {'Y': yt}));
      final d = controller.playTrack(track('C', {'SC': sc}));
      first.complete(media([format('a')]));
      await Future.wait([a, b, d]);
      expect(calls, ['YM', 'SC']);
      expect(backends, hasLength(2));
      expect(backends.first.disposed, isTrue);
      expect(backends.first.opens, 0);
      expect(backends.last.opens, 1);
      expect(c.read(playbackControllerProvider).request?.item.name, 'C');
      expect(c.read(playbackControllerProvider).phase, PlaybackPhase.active);
      await controller.toggle();
      expect(backends.last.snapshot.playing, isFalse);
      await controller.seek(const Duration(seconds: 10));
      expect(backends.last.snapshot.position, const Duration(seconds: 10));
      c.read(providerPolicyControllerProvider.notifier).setEnabled('SC', false);
      // stop is serialized behind any controls.
      await controller.stop();
      expect(backends.last.disposed, isTrue);
      expect(c.read(playbackControllerProvider).phase, PlaybackPhase.idle);
    },
  );
  test('failed or empty extraction disposes the unopened player', () async {
    final backends = <FakeBackend>[];
    var calls = 0;
    final c = ProviderContainer(
      overrides: [
        providerPolicyControllerProvider.overrideWith(FakePolicy.new),
        playbackResolverProvider.overrideWithValue((_) async {
          if (++calls == 1) throw const ExtractionException('network_error');
          return media([format('251', protocol: 'http_dash_segments')]);
        }),
        playbackBackendFactoryProvider.overrideWithValue(() {
          final backend = FakeBackend();
          backends.add(backend);
          return backend;
        }),
      ],
    );
    addTearDown(c.dispose);
    final controller = c.read(playbackControllerProvider.notifier);
    for (final code in ['network_error', 'no_formats']) {
      await controller.playTrack(track('A', {'YM': ym}));
      expect(c.read(playbackControllerProvider).error, code);
      expect(backends.last.opens, 0);
      expect(backends.last.disposed, isTrue);
    }
    expect(backends, hasLength(2));
  });

  test('disabling a provider during extraction disposes the staged player', () async {
    final started = Completer<void>();
    final resolved = Completer<ExtractedMedia>();
    final backend = FakeBackend();
    var calls = 0;
    final c = ProviderContainer(
      overrides: [
        providerPolicyControllerProvider.overrideWith(FakePolicy.new),
        playbackResolverProvider.overrideWithValue((_) {
          calls++;
          started.complete();
          return resolved.future;
        }),
        playbackBackendFactoryProvider.overrideWithValue(() => backend),
      ],
    );
    addTearDown(c.dispose);
    final controller = c.read(playbackControllerProvider.notifier);
    final playing = controller.playTrack(track('A', {'YM': ym}));
    await started.future;
    expect(backend.opens, 0);
    c.read(providerPolicyControllerProvider.notifier).setEnabled('YM', false);
    resolved.complete(media([format('251')]));
    await playing;
    await controller.stop();
    expect(backend.opens, 0);
    expect(backend.disposed, isTrue);
    await controller.playTrack(track('B', {'YM': ym}));
    expect(calls, 1);
    expect(c.read(playbackControllerProvider).phase, PlaybackPhase.idle);
  });

  test(
    'explicit possible source retains native identity and never changes original track',
    () async {
      final original = track('Original', {'Spotify': spotify});
      final calls = <PlaybackSource>[];
      final c = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          playbackResolverProvider.overrideWithValue((source) async {
            calls.add(source);
            return media([format('a')]);
          }),
          playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
        ],
      );
      addTearDown(c.dispose);
      final controller = c.read(playbackControllerProvider.notifier);
      await controller.playPossible(
        provider: 'Y',
        id: 'abcdefghijk',
        url: yt,
        title: 'Candidate version',
        artists: ['Candidate artist'],
        artwork: const [
          {'url': 'https://i.ytimg.com/vi/abcdefghijk/hqdefault.jpg'},
        ],
      );
      final request = c.read(playbackControllerProvider).request!;
      expect(request.possible, isTrue);
      expect(request.source.nativeId, 'abcdefghijk');
      expect(request.item.name, 'Candidate version');
      expect(request.item.source['artwork'], {
        'Y': [
          {'url': 'https://i.ytimg.com/vi/abcdefghijk/hqdefault.jpg'},
        ],
      });
      expect(original.links, {'Spotify': spotify});
      expect(calls.single.provider, 'Y');
      await controller.stop();
    },
  );
}
