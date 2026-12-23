import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/playback/application/music_queue.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/recommendations/application/related_tracks.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'playback_test.dart' show FakeBackend, FakePolicy, media, format;

MusicItem song(String n) => MusicItem(
  kind: MusicKind.track,
  name: n,
  artists: const ['Artist'],
  links: {'SC': 'https://soundcloud.com/fixture/$n'},
);
Future<void> flush() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  test(
    'automatic queue refuses genre-only candidates while manual add works',
    () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final q = c.read(musicQueueProvider.notifier);
      final weak = MusicItem(
        kind: MusicKind.track,
        name: 'Weak',
        artists: ['Other'],
        links: {'SC': 'https://soundcloud.com/fixture/weak'},
        source: {'recommendation_evidence': 'genreRadio'},
      );
      q.start([song('seed')], 0, radio: true);
      final state = c.read(musicQueueProvider);
      q.appendRecommended(
        [weak],
        epoch: state.autoplayEpoch,
        currentId: state.current!.id,
      );
      expect(c.read(musicQueueProvider).upcoming, isEmpty);
      q.add(weak);
      expect(c.read(musicQueueProvider).upcoming.single.item.name, 'Weak');
    },
  );

  test(
    'unavailable Autoplay waits for explicit retry and retains local fallback',
    () async {
      var calls = 0;
      final c = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          playbackResolverProvider.overrideWithValue(
            (_) async => media([format('251')]),
          ),
          playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
          relatedTracksLoaderProvider.overrideWithValue((_, _, _, _, _) async {
            calls++;
            return calls == 1
                ? RelatedTracksResult([
                    song('local'),
                  ], status: RelatedRecordingStatus.unavailable)
                : [song('remote')];
          }),
        ],
      );
      addTearDown(c.dispose);
      final p = c.read(playbackControllerProvider.notifier);
      final q = c.read(musicQueueProvider.notifier);
      await p.playRelatedTrack(song('a'));
      await flush();
      expect(
        c.read(musicQueueProvider).recommendationStatus,
        QueueRecommendationStatus.unavailable,
      );
      expect(c.read(musicQueueProvider).upcoming.single.item.name, 'local');
      await flush();
      expect(calls, 1);
      q.retryRecommendations();
      q.retryRecommendations();
      await flush();
      expect(calls, 2);
      expect(c.read(musicQueueProvider).upcoming.map((e) => e.item.name), [
        'local',
        'remote',
      ]);
      await p.stop();
    },
  );

  test(
    'recommendation tail preserves manual order, duplicates, suppression and repeat',
    () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final q = c.read(musicQueueProvider.notifier);
      MusicQueue read() => c.read(musicQueueProvider);
      final a = song('a'), b = song('b'), r = song('r');
      q.start([a, b, b], 0, radio: true);
      q.appendRecommended(
        [a, b, r, r],
        epoch: read().autoplayEpoch,
        currentId: read().current!.id,
      );
      expect(read().upcoming.map((e) => e.item.name), ['b', 'b', 'r']);
      q.add(song('manual'));
      expect(read().upcoming.map((e) => e.item.name), [
        'b',
        'b',
        'manual',
        'r',
      ]);
      expect(read().upcoming.last.recommended, isTrue);
      final epoch = read().autoplayEpoch;
      q.clearUpcoming();
      q.appendRecommended([r], epoch: epoch, currentId: read().current!.id);
      expect(read().upcoming, isEmpty);
      expect(read().mayRecommend, isFalse);
      q.startCurrentRadio();
      q.appendRecommended(
        [r],
        epoch: read().autoplayEpoch,
        currentId: read().current!.id,
      );
      expect(read().upcoming.single.recommended, isTrue);
      q.setRepeat(QueueRepeat.all);
      expect(read().upcoming, isEmpty);
      expect(read().mayRecommend, isFalse);
    },
  );

  test(
    'completion plays recommendation once; closed queue stays closed and manual entry stays first',
    () async {
      final players = <FakeBackend>[];
      var calls = 0;
      final c = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          playbackResolverProvider.overrideWithValue(
            (_) async => media([format('251')]),
          ),
          playbackBackendFactoryProvider.overrideWithValue(() {
            final b = FakeBackend();
            players.add(b);
            return b;
          }),
          relatedTracksLoaderProvider.overrideWithValue((
            seed,
            _,
            _,
            _,
            _,
          ) async {
            calls++;
            return seed.name == 'a' ? [song('r')] : [];
          }),
        ],
      );
      addTearDown(c.dispose);
      final p = c.read(playbackControllerProvider.notifier);
      final q = c.read(musicQueueProvider.notifier);
      await p.playTrack(song('a'));
      await flush();
      expect(calls, 0);
      await p.startTrackRadio(song('a'));
      await flush();
      expect(calls, 1);
      expect(c.read(musicQueueProvider).upcoming.single.recommended, isTrue);
      q.add(song('manual'));
      expect(c.read(musicQueueProvider).upcoming.map((e) => e.item.name), [
        'manual',
        'r',
      ]);
      await p.nextTrack();
      expect(c.read(playbackControllerProvider).request!.item.name, 'manual');
      final done = Completer<void>();
      final sub = c.listen(playbackControllerProvider, (_, v) {
        if (v.phase == PlaybackPhase.active &&
            v.request?.item.name == 'r' &&
            !done.isCompleted) {
          done.complete();
        }
      });
      addTearDown(sub.close);
      const completion = PlaybackSnapshot(
        ready: true,
        completed: true,
        duration: Duration(minutes: 3),
      );
      players.last.emit(completion);
      players.last.emit(completion);
      await done.future.timeout(const Duration(seconds: 2));
      expect(c.read(playbackControllerProvider).request!.item.name, 'r');
      expect(players, hasLength(3));
      await p.stop();
    },
  );

  test(
    'refills when pending drops below two without repeating an empty attempt',
    () async {
      var calls = 0;
      final c = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          playbackResolverProvider.overrideWithValue(
            (_) async => media([format('251')]),
          ),
          playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
          relatedTracksLoaderProvider.overrideWithValue((_, _, _, _, _) async {
            calls++;
            return calls == 1 ? [song('r1'), song('r2'), song('r3')] : [];
          }),
        ],
      );
      addTearDown(c.dispose);
      final p = c.read(playbackControllerProvider.notifier);
      final q = c.read(musicQueueProvider.notifier);
      await p.playRelatedTrack(song('a'));
      await flush();
      expect(calls, 1);
      final pending = c.read(musicQueueProvider).upcoming;
      q.remove(pending[0].id);
      q.remove(pending[1].id);
      await flush();
      expect(calls, 2);
      expect(
        c.read(musicQueueProvider).recommendationStatus,
        QueueRecommendationStatus.limited,
      );
      await flush();
      expect(calls, 2);
      await p.stop();
    },
  );

  test(
    'radio on current track does not restart; a new radio keeps manual entries',
    () async {
      final players = <FakeBackend>[];
      final c = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          playbackResolverProvider.overrideWithValue(
            (_) async => media([format('251')]),
          ),
          playbackBackendFactoryProvider.overrideWithValue(() {
            final b = FakeBackend();
            players.add(b);
            return b;
          }),
          relatedTracksLoaderProvider.overrideWithValue(
            (_, _, _, _, _) async => [],
          ),
        ],
      );
      addTearDown(c.dispose);
      final p = c.read(playbackControllerProvider.notifier);
      final q = c.read(musicQueueProvider.notifier);
      await p.playTrack(song('a'));
      await p.startTrackRadio(song('a'));
      await flush();
      expect(players, hasLength(1));
      expect(c.read(musicQueueProvider).autoplay, isTrue);
      q.add(song('manual'));
      await p.startTrackRadio(song('other'));
      await flush();
      expect(c.read(musicQueueProvider).current!.item.name, 'other');
      expect(c.read(musicQueueProvider).upcoming.first.item.name, 'manual');
      expect(c.read(musicQueueProvider).upcoming.first.manual, isTrue);
      await p.stop();
    },
  );

  for (final action in ['clear', 'pause', 'new-track', 'collection', 'policy']) {
    test('stale recommendation discarded after $action', () async {
      final gate = Completer<List<MusicItem>>();
      var calls = 0;
      bool Function()? cancelled;
      final c = ProviderContainer(
        overrides: [
          providerPolicyControllerProvider.overrideWith(FakePolicy.new),
          playbackResolverProvider.overrideWithValue(
            (_) async => media([format('251')]),
          ),
          playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
          relatedTracksLoaderProvider.overrideWithValue((
            seed,
            _,
            _,
            _,
            token,
          ) async {
            calls++;
            if (calls == 1) {
              cancelled = token;
              return gate.future;
            }
            return [];
          }),
        ],
      );
      addTearDown(c.dispose);
      final p = c.read(playbackControllerProvider.notifier);
      final q = c.read(musicQueueProvider.notifier);
      await p.playRelatedTrack(song('a'));
      await flush();
      expect(calls, 1);
      switch (action) {
        case 'clear':
          q.clearUpcoming();
        case 'pause':
          await p.pause();
        case 'new-track':
          await p.playRelatedTrack(song('other'));
          expect(c.read(musicQueueProvider).autoplay, isTrue);
        case 'collection':
          await p.playCollection([song('other'), song('next')], 0);
          expect(c.read(musicQueueProvider).autoplay, isFalse);
        case 'policy':
          c
              .read(providerPolicyControllerProvider.notifier)
              .setEnabled('Y', false);
      }
      expect(cancelled!(), isTrue);
      gate.complete([song('stale')]);
      await flush();
      expect(
        c
            .read(musicQueueProvider)
            .upcoming
            .where((e) => e.item.name == 'stale'),
        isEmpty,
      );
      if (action == 'new-track') expect(calls, 2);
      if (action == 'collection') {
        expect(calls, 1);
        expect(c.read(musicQueueProvider).upcoming.single.item.name, 'next');
      }
      await p.stop();
    });
  }
}
