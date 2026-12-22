import 'dart:async';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/app/router.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/detail_controller.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/library/application/local_track_attachments.dart';
import 'package:tunehub_app/features/library/domain/local_track_attachment.dart';
import 'package:tunehub_app/features/playback/application/playback_discovery.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/playback/presentation/player_sheets.dart';
import 'playback_test.dart' show FakeBackend, media, format;
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/discovery/presentation/detail_page.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_core/tunehub_core.dart';

import 'provider_matrix_test.dart' show MatrixProvider, setup;

// These tests are about online sources; do not invoke native path_provider.
class _EmptyLocalAttachments extends LocalTrackAttachmentController {
  @override
  Future<TrackAttachments> build() async => const {};
}

const _known = {'Spotify', 'SC'};

Hit _track(String provider, String id, {String videoType = ''}) => Hit(
  kind: 'tracks',
  platform: provider,
  id: id,
  title: 'Harbor Lights',
  artists: const ['Ari Vale', 'Mina Lane'],
  url: switch (provider) {
    'YM' => 'https://music.youtube.com/watch?v=$id',
    'Y' => 'https://www.youtube.com/watch?v=$id',
    _ => 'https://example.test/$provider/$id',
  },
  durationMs: 197000,
  youtubeId: provider == 'YM' || provider == 'Y' ? id : '',
  videoType: videoType,
);

MusicItem _item(Hit track, Map<String, String> links) => MusicItem(
  kind: MusicKind.track,
  name: track.title,
  artists: track.artists,
  links: links,
);

class _TrackProvider extends MatrixProvider {
  final List<Hit> tracks;
  List<Hit> cards;
  final unavailable = <String>{};
  Completer<void>? searchStarted;
  Future<ProviderResult>? nextSearch;

  _TrackProvider(super.platform, this.tracks) : cards = tracks;

  @override
  Future<ProviderResult> searchIdentity(
    MusicKind kind,
    String query, {
    int limit = 10,
  }) async {
    operation('identity');
    final pending = nextSearch;
    nextSearch = null;
    searchStarted?.complete();
    searchStarted = null;
    return pending ?? ProviderResult(cards);
  }

  @override
  Future<SourceDetail> fetchDetail(
    MusicItem item,
    String url,
    DetailOptions options,
  ) async {
    operation('detail');
    if (unavailable.contains(url)) {
      throw TimeoutException('Unavailable fixture');
    }
    return SourceDetail(tracks.singleWhere((track) => track.url == url));
  }
}

class _Fixture {
  final spotify = _TrackProvider('Spotify', [_track('Spotify', 'studio')]);
  late final _TrackProvider soundCloud;
  final music = _TrackProvider('YM', [
    _track('YM', 'abcdefghijk', videoType: 'MUSIC_VIDEO_TYPE_ATV'),
    _track('YM', 'lmnopqrstuv', videoType: 'MUSIC_VIDEO_TYPE_OMV'),
  ]);
  final youtube = _TrackProvider('Y', [
    _track('Y', '12345678901'),
    _track('Y', '12345678902'),
  ]);
  final store = LocalRepository(MemoryIdentityCacheStore());
  late final Discovery session;
  late final DetailEntry entry;

  _Fixture({bool includeYouTube = false, bool playableSoundCloud = false}) {
    final soundCloudTrack = _track('SC', 'studio');
    soundCloud = _TrackProvider('SC', [
      playableSoundCloud
          ? soundCloudTrack.copyWith(url: 'https://soundcloud.com/fixture/studio')
          : soundCloudTrack,
    ]);
    session = setup([spotify, soundCloud, music, youtube], store);
    session.updateSettings(active: {..._known, 'YM', if (includeYouTube) 'Y'});
    entry = session.entryFor(seed);
    addTearDown(session.dispose);
  }

  Hit get audio => music.tracks.first;
  Hit get video => music.tracks.last;
  Map<String, String> get verified => {
    'Spotify': spotify.tracks.single.url,
    'SC': soundCloud.tracks.single.url,
  };
  MusicItem get seed => _item(spotify.tracks.single, verified);
  int get requests =>
      spotify.requests +
      soundCloud.requests +
      music.requests +
      youtube.requests;
  Future<void> resolve() =>
      entry.load(mode: IdentityResolutionMode.missingOnly);
}

Widget _detail(_Fixture fixture) => ProviderScope(
  overrides: [
    discoveryProvider.overrideWithValue(fixture.session),
    navigationProvider.overrideWithValue(const TuneHubRouter()),
  ],
  child: MaterialApp(supportedLocales: AppLocalizations.supportedLocales, localizationsDelegates: AppLocalizations.localizationsDelegates, home: DetailScreen(entry: fixture.entry)),
);

Finder _row(Hit hit) =>
    find.byKey(ValueKey(('possible-source', hit.platform, hit.id)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('playback joins existing detail discovery and never auto-plays possible sources', () async {
    final fixture = _Fixture();
    final started = Completer<void>();
    final gate = Completer<ProviderResult>();
    fixture.music.searchStarted = started;
    fixture.music.nextSearch = gate.future;
    final detailWork = fixture.resolve();
    await started.future;
    final calls = <String>[];
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(fixture.session),
      localTrackAttachmentsProvider.overrideWith(_EmptyLocalAttachments.new),
      playbackDiscoveryEntryProvider.overrideWithValue(fixture.session.entryFor),
      playbackResolverProvider.overrideWithValue((source) async {
        calls.add(source.provider);
        return media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
    ]);
    try {
      final controller = container.read(playbackControllerProvider.notifier);
      final play = controller.playTrack(fixture.seed);
      expect(fixture.entry.discoverForPlayback(), same(detailWork));
      expect(container.read(playbackDiscoveryProvider).finding, isTrue);
      gate.complete(ProviderResult(fixture.music.tracks));
      await Future.wait([detailWork, play]);
      expect(calls, isEmpty);
      expect(container.read(playbackControllerProvider).phase, PlaybackPhase.idle);
      expect(container.read(playbackDiscoveryProvider).exhausted, isTrue);
      expect(container.read(playbackDiscoveryProvider).possibleSources.map((s) => s.id),
          [fixture.audio.id, fixture.video.id]);
      expect(fixture.entry.item.links, fixture.verified);
      await controller.stop();
    } finally {
      if (!gate.isCompleted) gate.complete(const ProviderResult([]));
      container.dispose();
    }
  });

  test('manual Detail resolution refreshes the failed player after background work ends', () async {
    final fixture = _Fixture(includeYouTube: true, playableSoundCloud: true);
    fixture.music.cards = [];
    fixture.youtube.cards = [];
    final attempts = <String>[];
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(fixture.session),
      localTrackAttachmentsProvider.overrideWith(_EmptyLocalAttachments.new),
      playbackDiscoveryEntryProvider.overrideWithValue(fixture.session.entryFor),
      playbackResolverProvider.overrideWithValue((source) async {
        attempts.add(source.provider);
        if (source.provider == 'SC') throw StateError('fixture failure');
        return media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
    ]);
    try {
      final controller = container.read(playbackControllerProvider.notifier);
      await controller.playTrack(fixture.seed);
      await fixture.entry.discoverForPlayback();
      expect(container.read(playbackDiscoveryProvider).running, isFalse);
      expect(container.read(playbackDiscoveryProvider).item!.links, fixture.verified);
      expect(container.read(playbackControllerProvider).phase, PlaybackPhase.failed);
      final alternate = fixture.youtube.tracks.first;
      fixture.youtube.cards = [alternate];
      await fixture.resolve();
      final discovered = container.read(playbackDiscoveryProvider).item!;
      expect(discovered.links['Y'], alternate.url);
      expect(container.read(playbackControllerProvider).request!.source.provider, 'SC');
      expect(attempts, ['SC']);
      await controller.playVerifiedSource(fixture.seed, 'Y', alternate.url);
      expect(attempts, ['SC', 'Y']);
      expect(container.read(playbackControllerProvider).phase, PlaybackPhase.active);
      await controller.stop();
    } finally {
      container.dispose();
    }
  });

  testWidgets('picker plays an unverified direct page only after an explicit choice', (tester) async {
    final fixture = _Fixture();
    // Same title and credits, but no duration to prove the exact recording.
    final weak = Hit(kind: 'tracks', platform: 'Y', id: fixture.youtube.tracks.first.id,
        title: fixture.audio.title, artists: fixture.audio.artists,
        url: fixture.youtube.tracks.first.url);
    fixture.youtube.tracks[0] = weak;
    fixture.youtube.cards = [weak];
    fixture.session.updateSettings(active: {..._known, 'Y'});
    await tester.runAsync(fixture.resolve);
    expect(fixture.entry.item.links, fixture.verified);
    expect(fixture.entry.possibleSources.single.id, weak.id);
    final attempts = <String>[];
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(fixture.session),
      localTrackAttachmentsProvider.overrideWith(_EmptyLocalAttachments.new),
      playbackDiscoveryEntryProvider.overrideWithValue(fixture.session.entryFor),
      playbackResolverProvider.overrideWithValue((source) async {
        attempts.add(source.url);
        return media([format('251')]);
      }),
      playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: container,
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(body: Builder(builder: (context) => TextButton(
          onPressed: () => openSourcePicker(context, item: fixture.seed),
          child: const Text('Open picker'),
        ))),
      ),
    ));
    await tester.tap(find.text('Open picker'));
    await tester.pumpAndSettle();
    expect(attempts, isEmpty);
    expect(find.text('No verified playable options yet.'), findsNothing);
    final row = find.byKey(ValueKey(('picker-candidate', 'Y', weak.id)));
    expect(find.descendant(of: row, matching: find.textContaining('Unverified candidate')), findsOneWidget);
    await tester.ensureVisible(row);
    await tester.tap(find.descendant(of: row, matching: find.byType(IconButton)));
    await tester.pumpAndSettle();
    final view = container.read(playbackControllerProvider);
    expect(view.request?.possible, isTrue);
    expect(view.sourceMode, SourceSelectionMode.manual);
    expect(attempts, [weak.url]);
    expect(fixture.entry.item.links, fixture.verified);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  test(
    'session candidates remain separate from verified links and disk state',
    () async {
      final fixture = _Fixture();
      await fixture.resolve();
      final view = DetailViewState.fromEntry(fixture.entry);
      expect(view.item.links, fixture.verified);
      expect(view.possibleSources.map((source) => source.id), [
        fixture.audio.id,
        fixture.video.id,
      ]);
      expect(view.possibleSources.first.url, fixture.audio.url);
      expect(view.possibleSources.first.artists, fixture.audio.artists);
      expect(view.possibleSources.first.durationMs, fixture.audio.durationMs);
      expect(view.possibleSources.first.videoType, fixture.audio.videoType);
      expect(() => view.possibleSources.clear(), throwsUnsupportedError);
      expect(fixture.session.entryFor(fixture.seed), same(fixture.entry));
      final requests = fixture.requests;
      await fixture.store.settled;
      final disk = (await fixture.store.detail(fixture.entry.key))!;
      expect(disk['snapshot']['identity'], isNull);
      expect(disk['snapshot']['possible_sources'], isNull);
      expect(
        (disk['source_samples'] as Map).keys,
        unorderedEquals(fixture.verified.values),
      );
      expect(disk['snapshot']['item']['links'], fixture.verified);

      final restored = setup([
        fixture.spotify,
        fixture.soundCloud,
        fixture.music,
      ], fixture.store);
      addTearDown(restored.dispose);
      await restored.restore();
      restored.updateSettings(active: _known);
      final reopened = restored.entryFor(fixture.seed);
      expect(reopened.possibleSources, isEmpty);
      await reopened.load();
      expect(reopened.item.links, fixture.verified);
      expect(reopened.possibleSources, isEmpty);
      expect(fixture.requests, requests);
    },
  );

  test(
    'known-only refresh retains candidates and authoritative results replace them',
    () async {
      final fixture = _Fixture();
      await fixture.resolve();
      expect(fixture.entry.possibleSources, hasLength(2));
      await fixture.entry.load(mode: IdentityResolutionMode.knownOnly);
      expect(fixture.entry.possibleSources, hasLength(2));
      fixture.music.cards = [];
      await fixture.resolve();
      expect(fixture.entry.possibleSources, isEmpty);
      expect(fixture.entry.item.links, fixture.verified);
      fixture.music.cards = fixture.music.tracks;
      await fixture.resolve();
      expect(fixture.entry.possibleSources, hasLength(2));
      fixture.music.cards = [fixture.audio];
      await fixture.resolve();
      expect(fixture.entry.possibleSources, isEmpty);
      expect(fixture.entry.item.links, {
        ...fixture.verified,
        'YM': fixture.audio.url,
      });
    },
  );

  test(
    'provider retry replaces only the retried provider candidates',
    () async {
      final fixture = _Fixture(includeYouTube: true);
      fixture.music.unavailable.add(fixture.video.url);
      await fixture.resolve();
      expect(
        fixture.entry.possibleSources.map((source) => source.provider),
        unorderedEquals(['YM', 'Y', 'Y']),
      );
      expect(fixture.entry.retryableProviders, contains('YM'));
      final youtubeRequests = fixture.youtube.requests;
      fixture.music.cards = [];
      await fixture.entry.load(force: true, target: 'YM');
      expect(fixture.entry.possibleSources.map((source) => source.provider), [
        'Y',
        'Y',
      ]);
      expect(fixture.entry.item.links, fixture.verified);
      expect(fixture.youtube.requests, youtubeRequests);
    },
  );

  test(
    'policy hides candidates and an older cancelled result cannot replace them',
    () async {
      final fixture = _Fixture();
      await fixture.resolve();
      final pending = Completer<ProviderResult>();
      final started = Completer<void>();
      fixture.music.nextSearch = pending.future;
      fixture.music.searchStarted = started;
      final stale = fixture.resolve();
      await started.future;
      expect(fixture.entry.possibleSources, hasLength(2));
      final requests = fixture.requests;
      fixture.session.updateSettings(active: _known);
      expect(fixture.entry.possibleSources, isEmpty);
      fixture.session.updateSettings(active: {..._known, 'YM'});
      expect(fixture.entry.possibleSources, hasLength(2));
      expect(fixture.requests, requests);

      fixture.music.unavailable.add(fixture.video.url);
      await fixture.resolve();
      expect(fixture.entry.possibleSources.single.id, fixture.audio.id);
      pending.complete(const ProviderResult([]));
      await stale;
      expect(fixture.entry.possibleSources.single.id, fixture.audio.id);
      expect(fixture.entry.item.links, fixture.verified);
    },
  );

  testWidgets(
    'track detail shows both candidates beside verified provider links',
    (tester) async {
      final fixture = _Fixture();
      await fixture.resolve();
      final requests = fixture.requests;
      await tester.binding.setSurfaceSize(const Size(900, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_detail(fixture));
      await tester.pumpAndSettle();
      final heading = find.text('Possible Sources');
      if (heading.evaluate().isEmpty) {
        await tester.scrollUntilVisible(heading, 140, scrollable: find.byType(Scrollable).first);
      }
      expect(heading, findsOneWidget);
      expect(_row(fixture.audio), findsOneWidget);
      expect(_row(fixture.video), findsOneWidget);
      expect(
        find.textContaining(
          'YouTube Music · Ari Vale, Mina Lane · 3:17 · Audio',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('3:17 · Video'), findsOneWidget);
      expect(
        find.textContaining('Multiple compatible editions.'),
        findsNWidgets(2),
      );
      expect(find.widgetWithText(OutlinedButton, 'Spotify'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'SoundCloud'), findsOneWidget);
      expect(
        find.widgetWithText(OutlinedButton, 'YouTube Music'),
        findsNothing,
      );
      expect(fixture.requests, requests);
      fixture.music.cards = [];
      await tester.tap(find.byTooltip('Item actions'));
      await tester.pumpAndSettle();
      expect(find.text('Resolve missing sources'), findsNothing);
      await tester.tap(find.text('Advanced'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Resolve missing sources'));
      await tester.pumpAndSettle();
      expect(find.text('Possible Sources'), findsNothing);
      expect(find.widgetWithText(OutlinedButton, 'Spotify'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'SoundCloud'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'an incomplete candidate opens externally without changing identity',
    (tester) async {
      final fixture = _Fixture();
      fixture.music.unavailable.add(fixture.video.url);
      await fixture.resolve();
      final requests = fixture.requests;
      final opened = <String>[];
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'launch');
        expect(call.arguments['useWebView'], false);
        opened.add(call.arguments['url'] as String);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.binding.setSurfaceSize(const Size(900, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_detail(fixture));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Another eligible source could not be checked.'),
        findsOneWidget,
      );
      expect(_row(fixture.video), findsNothing);
      await tester.ensureVisible(_row(fixture.audio));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: _row(fixture.audio),
          matching: find.byTooltip('Open in browser'),
        ),
      );
      await tester.pumpAndSettle();
      expect(opened, [fixture.audio.url]);
      expect(fixture.entry.item.links, fixture.verified);
      final candidateOnly = _item(fixture.audio, {'YM': fixture.audio.url});
      final projected = fixture.session.projectItem(candidateOnly)!;
      expect(projected.links, candidateOnly.links);
      expect(projected.source['canonical_id'], isNull);
      expect(fixture.requests, requests);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
