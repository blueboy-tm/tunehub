import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/history/application/listening_history_controller.dart';
import 'package:tunehub_app/features/history/application/listening_recorder.dart';
import 'package:tunehub_app/features/history/data/file_listening_history_repository.dart';
import 'package:tunehub_app/features/history/domain/listening_event.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_core/identity_file_store.dart';
import 'package:tunehub_core/tunehub_core.dart';

import 'playback_test.dart' show FakeBackend, FakePolicy, format, media;

const _sc = 'https://soundcloud.com/fixture/track';
const _ym = 'https://music.youtube.com/watch?v=abcdefghijk';
final _base = DateTime.utc(2026, 12, 16);

PlaybackRequest _request(String provider, String url, {bool possible = false}) => PlaybackRequest(
  MusicItem(kind: MusicKind.track, name: 'Fixture track', artists: ['Artist'],
      links: {provider: url}, source: {'signed_stream': 'must-not-persist'}),
  PlaybackSource(provider, url), possible: possible,
);

PlaybackSnapshot _snapshot(int position, {bool playing = true, bool ready = true,
    bool buffering = false, bool completed = false}) => PlaybackSnapshot(
  position: Duration(seconds: position), duration: const Duration(minutes: 3),
  playing: playing, ready: ready, buffering: buffering, completed: completed,
);

class _Fixture {
  final FileListeningHistoryRepository repository;
  late final ListeningRecorder recorder;
  Duration elapsed = Duration.zero;
  int _id = 0;
  final backend = Object();
  final request = _request('SC', _sc);

  _Fixture(this.repository) {
    recorder = ListeningRecorder(repository, elapsed: () => elapsed,
        clock: () => _base.add(elapsed),
        newId: () => (++_id).toRadixString(16).padLeft(32, '0'));
  }

  void sample(int position, {int seconds = 1, bool playing = true,
      bool ready = true, bool buffering = false, bool enabled = true,
      bool completed = false, PlaybackRequest? source, Object? player}) {
    elapsed += Duration(seconds: seconds);
    recorder.sample(source ?? request, _snapshot(position, playing: playing,
        ready: ready, buffering: buffering, completed: completed),
        player ?? backend, enabled: enabled);
  }

  void play(int from, int to, {PlaybackRequest? source, Object? player}) {
    for (var i = from; i <= to; i++) {
      sample(i, source: source, player: player);
    }
  }
}

void main() {
  late Directory directory;
  late File file;
  late FileListeningHistoryRepository repository;
  late _Fixture f;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('listening-history-');
    file = File('${directory.path}/listening-history.json');
    repository = FileListeningHistoryRepository(file, clock: () => _base);
    f = _Fixture(repository);
  });
  tearDown(() async { await directory.delete(recursive: true); });

  test('opening, failed or shorter-than-threshold attempts never create an event', () async {
    f.recorder.begin();
    f.sample(0, ready: false);
    f.sample(0, playing: false);
    f.play(0, 9);
    f.recorder.end();
    expect((await repository.read()).events, isEmpty);
    expect(await file.exists(), isFalse);
  });

  test('threshold and subsequent checkpoints update a single durable event', () async {
    f.recorder.begin();
    f.play(0, 10);
    final first = (await repository.read()).events.single;
    expect(first.listenedMs, 10000);
    f.play(11, 25);
    // Read through the writer's queue to verify the periodic checkpoint.
    final checkpoint = (await repository.read()).events.single;
    expect(checkpoint.id, first.id);
    expect(checkpoint.listenedMs, 25000);
    f.play(26, 27);
    f.recorder.end();
    // End enqueues the final checkpoint without blocking playback. Drain
    // that repository's queue before simulating a process restart.
    final committed = (await repository.read()).events.single;
    expect(committed.id, first.id);
    expect(committed.listenedMs, 27000);
    final history = await FileListeningHistoryRepository(file, clock: () => _base).read();
    final event = history.events.single;
    expect(event.id, first.id);
    expect(event.listenedMs, 27000);
    expect(event.lastPlayedAt.isAfter(first.lastPlayedAt), isTrue);
    expect(history.lastPlayed({event.reference.key}), event.lastPlayedAt);
    expect(history.playCount({event.reference.key}), 1);
    expect(await file.readAsString(), isNot(contains('must-not-persist')));
  });

  test('pause, buffering, duplicate updates, seek and long gaps are not listened time', () async {
    f.recorder.begin();
    f.play(0, 5);
    f.sample(5, seconds: 20, playing: false);
    f.sample(5, seconds: 20, buffering: true);
    f.sample(5);
    f.sample(5, seconds: 2);
    f.sample(6);
    f.recorder.suspend();
    f.sample(120);
    f.sample(121);
    f.recorder.resume();
    f.sample(121);
    f.sample(122, seconds: 30);
    f.sample(160);
    f.play(161, 164);
    f.recorder.end();
    expect((await repository.read()).events.single.listenedMs, 10000);
  });

  test('backend or verified source replacement keeps one session and ignores timeline jumps', () async {
    f.recorder.begin();
    f.play(0, 6);
    final replacement = Object();
    final alternate = _request('YM', _ym);
    f.play(70, 76, player: replacement, source: alternate);
    f.recorder.end();
    final event = (await repository.read()).events.single;
    expect(event.listenedMs, 12000);
    expect(event.reference.url, _sc);
    expect(event.project({'YM'}), isNull);
  });

  test('new play and replay count separately; completion cannot fake a full listen', () async {
    f.recorder.begin();
    f.sample(0);
    f.sample(180, completed: true);
    expect((await repository.read()).events, isEmpty);
    f.play(0, 10);
    f.sample(180, completed: true);
    f.recorder.begin();
    f.play(0, 10);
    f.recorder.end();
    final history = await repository.read();
    expect(history.events, hasLength(2));
    expect(history.events.map((e) => e.listenedMs), everyElement(10000));
    expect(history.playCount({history.events.first.reference.key}), 2);
  });

  test('clear discards pending checkpoints and only later qualified progress returns', () async {
    f.recorder.begin();
    f.play(0, 10);
    await repository.clear();
    f.recorder.discontinuity();
    expect((await repository.read()).events, isEmpty);
    f.play(11, 20);
    expect((await repository.read()).events, isEmpty);
    f.sample(21);
    f.recorder.end();
    expect((await repository.read()).events.single.listenedMs, 10000);
  });

  test('disabled sources, malformed references and metadata-only sources do not count', () async {
    f.recorder.begin();
    for (var i = 0; i < 20; i++) {
      f.sample(i, enabled: false);
    }
    f.play(0, 20, source: _request('Spotify', 'https://open.spotify.com/track/1234567890123456789012'));
    f.play(0, 20, source: _request('SC', 'https://soundcloud.com/fixture/track?token=secret'));
    f.recorder.end();
    expect((await repository.read()).events, isEmpty);
    f.recorder.begin();
    f.play(0, 10, source: _request('YM', _ym, possible: true));
    f.recorder.end();
    expect((await repository.read()).events.single.reference.url, _ym);
  });

  test('history retention is bounded and independent of cache; corrupt data fails closed', () async {
    final ref = LibraryReference(MusicKind.track, 'SC', _sc);
    ListeningEvent event(int id, DateTime stamp) => ListeningEvent(
      id: id.toRadixString(16).padLeft(32, '0'), reference: ref,
      title: 'Fixture', artists: [], startedAt: stamp, lastPlayedAt: stamp,
      listenedMs: 10000,
    );
    final events = [event(2000, _base.subtract(const Duration(days: 91))),
      for (var i = 1; i <= 1001; i++) event(i, _base.subtract(Duration(seconds: i)))];
    await file.writeAsString(jsonEncode(ListeningHistory(events).toJson()));
    final cache = LocalRepository.file('${directory.path}/library.json');
    final identity = FileIdentityCacheStore('${directory.path}/identity.json');
    await cache.write(Collection.entity, 'sample', {'name': 'Fixture'});
    await (cache.store as ManagedCacheStore).clear();
    await identity.clear();
    expect((await repository.read()).events, hasLength(1000));
    expect(jsonDecode(await file.readAsString())['events'], hasLength(1000));
    const corrupt = '{broken';
    await file.writeAsString(corrupt);
    await expectLater(repository.record(event(5000, _base), revision: repository.revision), throwsFormatException);
    expect(await file.readAsString(), corrupt);
    await repository.clear();
    expect((await repository.read()).events, isEmpty);
  });

  test('playback controller records committed backend only, seek is not listening', () async {
    final player = FakeBackend();
    final container = ProviderContainer(overrides: [
      providerPolicyControllerProvider.overrideWith(FakePolicy.new),
      playbackResolverProvider.overrideWithValue((_) async => media([format('fixture')])),
      playbackBackendFactoryProvider.overrideWithValue(() => player),
      listeningRecorderProvider.overrideWithValue(f.recorder),
    ]);
    final controller = container.read(playbackControllerProvider.notifier);
    try {
      await controller.playTrack(f.request.item);
      expect(container.read(playbackControllerProvider).phase, PlaybackPhase.active);
      for (var i = 1; i <= 10; i++) {
        f.elapsed += const Duration(seconds: 1);
        player.emit(_snapshot(i));
        await Future<void>.delayed(Duration.zero);
      }
      await controller.seek(const Duration(seconds: 90));
      await Future<void>.delayed(Duration.zero);
      await controller.stop();
      expect((await repository.read()).events.single.listenedMs, 10000);
    } finally {
      container.dispose();
    }
  });
}
