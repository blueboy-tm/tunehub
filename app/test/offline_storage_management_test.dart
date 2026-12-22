import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/library/application/library_dependencies.dart';
import 'package:tunehub_app/features/library/application/download_quality_attachment.dart';
import 'package:tunehub_app/features/library/application/local_track_attachments.dart';
import 'package:tunehub_app/features/library/application/local_track_provider.dart';
import 'package:tunehub_app/features/library/application/playlists_controller.dart';
import 'package:tunehub_app/features/library/application/saved_items_controller.dart';
import 'package:tunehub_app/features/library/data/file_library_repository.dart';
import 'package:tunehub_app/features/library/data/file_playlist_repository.dart';
import 'package:tunehub_app/features/library/data/local_track_store.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/library/domain/local_track_attachment.dart';
import 'package:tunehub_app/features/library/domain/local_track_reference.dart';
import 'package:tunehub_app/features/library/presentation/offline_storage_manager.dart';
import 'package:tunehub_app/features/library/presentation/download_manager_page.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/application/music_queue.dart';
import 'package:tunehub_app/features/playback/application/playback_discovery.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'playback_test.dart' show FakeBackend;

class _Policy extends ProviderPolicyController {
  @override
  ProviderSelection build() => ProviderSelection(active: ['SC']);
}

class _FlakyInventoryStore extends LocalTrackStore {
  _FlakyInventoryStore(super.root);
  int reads = 0;
  @override
  Future<Map<String, int>> assetSizes() async {
    if (++reads == 1) throw StateError('fixture inventory unavailable');
    return {};
  }
}

class _Fixture {
  _Fixture(this.temp, this.store, this.library, this.playlists, this.container);
  final Directory temp;
  final LocalTrackStore store;
  final FileLibraryRepository library;
  final FilePlaylistRepository playlists;
  final ProviderContainer container;
  LocalTrackAttachmentController get controller =>
      container.read(localTrackAttachmentsProvider.notifier);
  TrackAttachments get map =>
      container.read(localTrackAttachmentsProvider).requireValue;
  Future<MusicItem> make(String filename) async {
    final draft = await store.prepare(XFile('test/fixtures/$filename'));
    await store.commit(draft);
    await draft.dispose();
    return draft.item;
  }

  static Future<_Fixture> create() async {
    final temp = await Directory.systemTemp.createTemp('offline-storage-');
    final store = LocalTrackStore(Directory('${temp.path}/assets'));
    final library = FileLibraryRepository(File('${temp.path}/library.json'));
    final playlists = FilePlaylistRepository(
      File('${temp.path}/playlists.json'),
    );
    final container = ProviderContainer(
      overrides: [
        localTrackStoreProvider.overrideWith((_) async => store),
        libraryRepositoryProvider.overrideWithValue(library),
        playlistRepositoryProvider.overrideWithValue(playlists),
        providerPolicyControllerProvider.overrideWith(_Policy.new),
        playbackDiscoveryEntryProvider.overrideWithValue(null),
        playbackBackendFactoryProvider.overrideWithValue(FakeBackend.new),
      ],
    );
    await container.read(localTrackAttachmentsProvider.future);
    return _Fixture(temp, store, library, playlists, container);
  }

  Future<void> dispose() async {
    container.dispose();
    await temp.delete(recursive: true);
  }
}

LibraryReference anchor(String id) => LibraryReference(
  MusicKind.track,
  'SC',
  'https://soundcloud.com/fixture/$id',
);
AttachmentQualitySlot slot(LibraryReference a, int bitrate) =>
    AttachmentQualitySlot(a.provider, a.url, 'audio', 'aac', bitrate, null);
MusicItem online(LibraryReference a) => MusicItem(
  kind: MusicKind.track,
  name: 'Online ${a.url.split('/').last}',
  links: {a.provider: a.url},
);
String file(MusicItem i) => i.links[localTrackProvider]!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'deletes only selected quality, physically frees last shared asset, keeps online rows',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      final a = anchor('a'), b = anchor('b');
      final one = file(await f.make('local_tagged_audio.mp3'));
      final two = file(await f.make('local_tone.aac'));
      await f.library.save(online(a), 'SC', enabled: {'SC'});
      await f.library.save(online(b), 'SC', enabled: {'SC'});
      await f.controller.attachQuality(a, slot(a, 128).id, one);
      await f.controller.attachQuality(a, slot(a, 320).id, two);
      await f.controller.attachQuality(b, slot(b, 128).id, one);
      final versions = offlineAttachmentVersions(f.map);
      expect(versions, hasLength(3));
      final bytes = await f.store.assetSize(one);
      expect(
        await f.controller.deleteVersion(
          versions.firstWhere(
            (v) => v.anchorKey == a.key && v.reference == one,
          ),
        ),
        0,
      );
      expect(await f.store.mediaFor(one), isNotNull);
      expect(f.map[a.key], two);
      expect(
        await f.controller.deleteVersion(
          offlineAttachmentVersions(
            f.map,
          ).singleWhere((v) => v.anchorKey == b.key),
        ),
        bytes,
      );
      expect(await f.store.mediaFor(one), isNull);
      expect(await f.store.assetSize(one), 0);
      expect(await f.store.mediaFor(two), isNotNull);
      expect(
        (await f.library.read()).entries.map((e) => e.reference.key),
        containsAll([a.key, b.key]),
      );
      expect(localQualityReferences(online(a), f.map), [two]);
    },
  );

  test(
    'standalone saved and playlist-only tracks prevent physical deletion',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      final a = anchor('a');
      final item = await f.make('local_tagged_audio.mp3');
      final reference = file(item);
      final local = LibraryReference(
        MusicKind.track,
        localTrackProvider,
        reference,
      );
      final saved = await f.library.save(
        item,
        localTrackProvider,
        enabled: {localTrackProvider},
      );
      final playlist = await f.playlists.create('Local only');
      await f.playlists.addTrack(
        playlist,
        item,
        local,
        enabled: {localTrackProvider},
      );
      await f.controller.attach(a, reference);
      expect(
        await f.controller.deleteVersion(
          offlineAttachmentVersions(f.map).single,
        ),
        0,
      );
      expect(await f.store.mediaFor(reference), isNotNull);
      await f.library.remove(saved.id);
      await expectLater(f.controller.deleteOrphan(reference), throwsStateError);
      final p = (await f.playlists.read()).find(playlist)!;
      await f.playlists.removeTrack(playlist, p.tracks.single.id);
      expect(await f.controller.deleteOrphan(reference), greaterThan(0));
      expect(await f.store.mediaFor(reference), isNull);
      await expectLater(
        f.container
            .read(savedItemsControllerProvider.notifier)
            .setSaved(item, local, saved: true),
        throwsStateError,
      );
    },
  );

  test(
    'manual and quality slots sharing the same file remain independently owned',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      final a = anchor('a');
      final reference = file(await f.make('local_tagged_audio.mp3'));
      await f.controller.attach(a, reference);
      await f.controller.attachQuality(a, slot(a, 128).id, reference);
      expect(offlineAttachmentVersions(f.map), hasLength(2));
      final quality = offlineAttachmentVersions(
        f.map,
      ).singleWhere((v) => v.slot != null);
      expect(await f.controller.deleteVersion(quality), 0);
      expect(offlineAttachmentVersions(f.map).single.slot, isNull);
      expect(
        await f.controller.deleteVersion(
          offlineAttachmentVersions(f.map).single,
        ),
        greaterThan(0),
      );
      expect(await f.store.mediaFor(reference), isNull);
    },
  );

  test('legacy manual ownership survives identical quality download', () async {
    final f = await _Fixture.create();
    addTearDown(f.dispose);
    final a = anchor('legacy');
    final reference = file(await f.make('local_tagged_audio.mp3'));
    await File(
      '${f.store.root.path}/attachments.json',
    ).writeAsString(jsonEncode({a.key: reference}));
    await f.controller.attachQuality(a, slot(a, 128).id, reference);
    final quality = offlineAttachmentVersions(
      f.map,
    ).singleWhere((v) => v.slot != null);
    expect(await f.controller.deleteVersion(quality), 0);
    expect(await f.store.mediaFor(reference), isNotNull);
    expect(offlineAttachmentVersions(f.map).single.slot, isNull);
  });

  test(
    'startup removes only abandoned staging, not content or attachment mappings',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      final a = anchor('a');
      final reference = file(await f.make('local_tagged_audio.mp3'));
      await f.controller.attach(a, reference);
      final stale = await f.store.root.createTemp('.download-');
      await File('${stale.path}/old.m3u8').writeAsString('#EXTM3U');
      await f.store.recoverStaging();
      expect(await stale.exists(), isFalse);
      expect(await f.store.mediaFor(reference), isNotNull);
      expect(
        await File('${f.store.root.path}/attachments.json').exists(),
        isTrue,
      );
    },
  );

  test(
    'draft reservations prevent reclamation before the import is committed to a collection',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      final item = await f.make('local_tagged_audio.mp3');
      final reference = file(item);
      final draft = await f.store.prepare(
        XFile('test/fixtures/local_tagged_audio.mp3'),
      );
      try {
        expect(file(draft.item), reference);
        expect(await f.controller.deleteOrphan(reference), 0);
        expect(await f.store.mediaFor(reference), isNotNull);
        await f.store.commit(draft);
      } finally {
        await draft.dispose();
      }
      expect(await f.controller.deleteOrphan(reference), greaterThan(0));
    },
  );

  test(
    'download reuses linked attachment anchor across persisted identity members',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      final a = anchor('a');
      final b = LibraryReference(
        MusicKind.track,
        'YM',
        'https://music.youtube.com/watch?v=abcdefghijk',
      );
      final item = MusicItem(
        kind: MusicKind.track,
        name: 'Same recording',
        links: {a.provider: a.url, b.provider: b.url},
      );
      await f.library.save(item, a.provider, enabled: {a.provider, b.provider});
      await f.library.reconcileIdentity(
        LibraryIdentity([
          LibraryIdentityMember(a, 'a', 'isrc', isrc: 'USAAA0000001'),
          LibraryIdentityMember(b, 'b', 'isrc', isrc: 'USAAA0000001'),
        ]),
      );
      final reference = file(await f.make('local_tagged_audio.mp3'));
      await f.controller.attach(b, reference);
      final destination = await collectionDownloadDestination(
        item,
        a,
        f.library,
        f.playlists,
        attachments: f.map,
      );
      expect(destination.anchor.key, b.key);
      final other = file(await f.make('local_tone.aac'));
      await f.controller.attachQuality(
        destination.anchor,
        slot(a, 320).id,
        other,
      );
      final entry = (await f.library.read()).entries.single;
      expect(
        projectAttachedEntry(entry, {}, [], f.map)?.links[localTrackProvider],
        reference,
      );
      expect(localQualityReferences(item, f.map), [reference, other]);
    },
  );

  test('active local playback cannot delete its asset until stopped', () async {
    final f = await _Fixture.create();
    addTearDown(f.dispose);
    final a = anchor('a');
    final reference = file(await f.make('local_tagged_audio.mp3'));
    await f.controller.attach(a, reference);
    final playback = f.container.read(playbackControllerProvider.notifier);
    await playback.playTrack(withAttachedAudio(online(a), f.map));
    expect(
      f.container.read(playbackControllerProvider).phase,
      PlaybackPhase.active,
    );
    final version = offlineAttachmentVersions(f.map).single;
    await expectLater(f.controller.deleteVersion(version), throwsStateError);
    expect(await f.store.mediaFor(reference), isNotNull);
    await playback.stop();
    expect(await f.controller.deleteVersion(version), greaterThan(0));
  });

  testWidgets('offline storage inventory error can be retried in place', (
    tester,
  ) async {
    final root = await tester.runAsync(
      () => Directory.systemTemp.createTemp('offline-retry-'),
    );
    final store = _FlakyInventoryStore(root!);
    addTearDown(() => root.delete(recursive: true));
    final container = ProviderContainer(
      overrides: [
        localTrackStoreProvider.overrideWith((_) async => store),
        libraryRepositoryProvider.overrideWithValue(
          FileLibraryRepository(File('${root.path}/library.json')),
        ),
        playlistRepositoryProvider.overrideWithValue(
          FilePlaylistRepository(File('${root.path}/lists.json')),
        ),
        providerPolicyControllerProvider.overrideWith(_Policy.new),
        playbackDiscoveryEntryProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    await tester.runAsync(
      () => container.read(localTrackAttachmentsProvider.future),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(body: OfflineStoragePanel(embedded: true)),
        ),
      ),
    );
    await tester.runAsync(() async {
      for (var i = 0; i < 300 && find.widgetWithText(TextButton, 'Retry').evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    final l = AppLocalizations.of(
      tester.element(find.byType(OfflineStoragePanel)),
    )!;
    expect(find.text(l.offlineStorageFailed), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(TextButton, l.retry));
      for (
        var i = 0;
        i < 100 && find.text(l.offlineStorageEmpty).evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    expect(store.reads, greaterThanOrEqualTo(2));
    expect(find.text(l.offlineStorageEmpty), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'active local file in a track-filtered manager offers stop and delete',
    (tester) async {
      late _Fixture f;
      late String reference;
      late int queuedId;
      final a = anchor('playing');
      await tester.runAsync(() async {
        f = await _Fixture.create();
        reference = file(await f.make('local_tagged_audio.mp3'));
        await f.controller.attachQuality(a, slot(a, 128).id, reference);
        await f.library.save(online(a), 'SC', enabled: {'SC'});
        await f.container
            .read(playbackControllerProvider.notifier)
            .playTrack(withAttachedAudio(online(a), f.map));
        f.container.read(musicQueueProvider.notifier).start([
          online(a),
          online(anchor('next')),
        ], 0);
        queuedId = f.container.read(musicQueueProvider).upcoming.single.id;
      });
      addTearDown(f.dispose);
      expect(
        f.container.read(playbackControllerProvider).phase,
        PlaybackPhase.active,
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: f.container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () =>
                      openOfflineStorageManager(context, anchors: {a.key}),
                  child: const Text('Open track storage'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        await tester.tap(find.text('Open track storage'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        for (
          var i = 0;
          i < 30 && find.byTooltip('Delete offline file').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
      final delete = find.byTooltip('Delete offline file');
      await tester.tap(delete);
      await tester.pumpAndSettle();
      expect(find.text('Stop and delete'), findsOneWidget);
      final confirmation = find.byType(AlertDialog).last;
      expect(
        find.descendant(of: confirmation, matching: find.text(online(a).name)),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: confirmation,
          matching: find.textContaining('SoundCloud'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: confirmation,
          matching: find.textContaining('128 kbps'),
        ),
        findsOneWidget,
      );
      // Merely opening/cancelling confirmation must not stop or erase audio.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        f.container.read(playbackControllerProvider).phase,
        PlaybackPhase.active,
      );
      await tester.tap(delete);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(FilledButton, 'Stop and delete'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        for (
          var i = 0;
          i < 300 && find.textContaining('Freed').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(await f.store.mediaFor(reference), isNull);
      });
      await tester.pumpAndSettle();
      expect(
        f.container.read(playbackControllerProvider).phase,
        PlaybackPhase.idle,
      );
      expect(f.container.read(musicQueueProvider).upcoming.single.id, queuedId);
      expect(f.map, isEmpty);
      expect(find.textContaining('Freed'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('unified downloads page switches tabs and reclaims storage', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 720);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late _Fixture f;
    late String reference;
    await tester.runAsync(() async {
      f = await _Fixture.create();
      final a = anchor('a');
      reference = file(await f.make('local_tagged_audio.mp3'));
      await f.controller.attachQuality(a, slot(a, 128).id, reference);
      await f.library.save(online(a), 'SC', enabled: {'SC'});
    });
    addTearDown(() => f.dispose());
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: f.container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const DownloadManagerPage(),
        ),
      ),
    );
    expect(find.text('Transfers'), findsOneWidget);
    expect(find.text('Offline storage'), findsOneWidget);
    expect(find.byTooltip('Delete offline file'), findsNothing);
    await tester.runAsync(() async {
      await tester.tap(find.text('Offline storage'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      for (
        var i = 0;
        i < 30 && find.byTooltip('Delete offline file').evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(find.text('Offline storage'), findsOneWidget);
    final delete = find.byTooltip('Delete offline file');
    expect(delete, findsOneWidget);
    await tester.tap(delete);
    await tester.pumpAndSettle();
    expect(find.text('Delete offline file'), findsWidgets);
    await tester.runAsync(() async {
      await tester.tap(
        find.widgetWithText(FilledButton, 'Delete offline file'),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      for (
        var i = 0;
        i < 30 &&
            find.text('No removable offline versions.').evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await tester.pump();
      }
      expect(await f.store.mediaFor(reference), isNull);
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('Freed'), findsOneWidget);
    expect(f.map, isEmpty);
    expect(
      find.text('No removable offline versions.'),
      findsOneWidget,
      reason: tester
          .widgetList<Text>(find.byType(Text))
          .map((w) => w.data)
          .join(' | '),
    );
    await tester.tap(find.text('Transfers'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Delete offline file'), findsNothing);
    expect(find.text('No removable offline versions.'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
