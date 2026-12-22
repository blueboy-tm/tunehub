import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/app/router.dart';
import 'package:tunehub_app/features/library/application/download_manager.dart';
import 'package:tunehub_app/features/library/application/download_quality_attachment.dart';
import 'package:tunehub_app/features/library/application/library_dependencies.dart';
import 'package:tunehub_app/features/library/application/local_track_attachments.dart';
import 'package:tunehub_app/features/library/application/local_track_provider.dart';
import 'package:tunehub_app/features/library/application/playlists_controller.dart';
import 'package:tunehub_app/features/library/data/direct_media_download.dart';
import 'package:tunehub_app/features/library/data/file_library_repository.dart';
import 'package:tunehub_app/features/library/data/file_playlist_repository.dart';
import 'package:tunehub_app/features/library/data/local_track_store.dart';
import 'package:tunehub_app/features/library/data/hls_media_probe.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/library/domain/local_track_attachment.dart';
import 'package:tunehub_app/features/library/presentation/download_manager_page.dart';
import 'package:tunehub_app/features/playback/presentation/download_quality_dialog.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_core/tunehub_core.dart';

class _RealHttp extends HttpOverrides {}

const page = 'https://music.youtube.com/watch?v=abcdefghijk';
final anchor = LibraryReference(MusicKind.track, 'YM', page);
final item = MusicItem(
  kind: MusicKind.track,
  name: 'Fixture recording',
  links: {'YM': page},
);
AttachmentQualitySlot slot(int rate) =>
    AttachmentQualitySlot('YM', page, 'audio', 'aac', rate, null);
Uri url(int rate) => Uri.https('fixture.invalid', '/media', {'rate': '$rate'});

EnqueueDownloadResult add(
  DownloadManagerController manager,
  int rate, {
  Uri? link,
}) => manager.enqueue(
  url: link ?? url(rate),
  item: item,
  anchor: anchor,
  slot: slot(rate),
  label: 'AAC $rate',
);

class _Controlled extends QualityDownload {
  _Controlled()
    : super(
        () async => throw UnimplementedError(),
        (_, _, _) async {},
        (_, _) async => throw UnimplementedError(),
        (_) {},
      );
  final end = Completer<void>();
  late void Function(int, int?) progress;
  late void Function() finishing;
  Uri? receivedUrl;
  bool cancelled = false;
  @override
  Future<void> run({
    required Uri url,
    required MusicItem item,
    required LibraryReference anchor,
    required AttachmentQualitySlot slot,
    required void Function(int, int?) onProgress,
    void Function(int, int)? onChunks,
    required void Function() onFinishing,
  }) {
    receivedUrl = url;
    progress = onProgress;
    finishing = onFinishing;
    return end.future;
  }

  @override
  void cancel() {
    cancelled = true;
    if (!end.isCompleted) end.completeError(const DownloadCancelled());
  }

  void finish() {
    progress(1000, 1000);
    finishing();
    end.complete();
  }
}

class _FlakyLibrary extends FileLibraryRepository {
  _FlakyLibrary(super.file);
  bool failOnce = true;
  @override
  Future<LibraryEntry> save(
    MusicItem item,
    String provider, {
    required Set<String> enabled,
  }) async {
    if (failOnce) {
      failOnce = false;
      throw FileSystemException('fixture write failure');
    }
    return super.save(item, provider, enabled: enabled);
  }
}

class _GatedLibrary extends FileLibraryRepository {
  _GatedLibrary(super.file);
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<LibraryEntry> save(
    MusicItem item,
    String provider, {
    required Set<String> enabled,
  }) async {
    if (!entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    return super.save(item, provider, enabled: enabled);
  }
}

Future<void> until(bool Function() condition) async {
  for (var i = 0; i < 300; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('Timed out waiting for queue condition');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'bounded simultaneous jobs, duplicate guard, queued and running cancellation, retry and history',
    () async {
      final runs = <_Controlled>[];
      final container = ProviderContainer(
        overrides: [
          qualityDownloadProvider.overrideWithValue(() {
            final run = _Controlled();
            runs.add(run);
            return run;
          }),
        ],
      );
      addTearDown(container.dispose);
      final manager = container.read(downloadManagerProvider.notifier);
      for (final rate in [64, 96, 128, 160, 192]) {
        expect(add(manager, rate), EnqueueDownloadResult.queued);
      }
      expect(runs, hasLength(3));
      expect(add(manager, 64), EnqueueDownloadResult.duplicate);
      List<DownloadJob> jobs() => container.read(downloadManagerProvider);
      expect(jobs().map((j) => j.phase), [
        DownloadJobPhase.downloading,
        DownloadJobPhase.downloading,
        DownloadJobPhase.downloading,
        DownloadJobPhase.queued,
        DownloadJobPhase.queued,
      ]);
      manager.cancel(jobs().last.id);
      expect(jobs().last.phase, DownloadJobPhase.cancelled);
      final first = jobs().first.id;
      runs.first.progress(500, 500);
      expect(jobs().first.progress, 1);
      runs.first.finishing();
      manager.cancel(first);
      expect(runs.first.cancelled, isFalse);
      runs.first.end.complete();
      await pumpEventQueue();
      expect(runs, hasLength(4));
      expect(jobs().first.phase, DownloadJobPhase.completed);
      expect(manager.retryLink(first), isNull);
      final second = jobs()[1].id;
      runs[1].progress(123, 1000);
      manager.cancel(second);
      await pumpEventQueue();
      expect(
        jobs().firstWhere((j) => j.id == second).phase,
        DownloadJobPhase.cancelled,
      );
      expect(jobs().firstWhere((j) => j.id == second).received, 123);
      final updated = Uri.https('fixture.invalid', '/new');
      expect(manager.retry(second, updated), EnqueueDownloadResult.queued);
      expect(runs, hasLength(5));
      expect(runs.last.receivedUrl, updated);
      runs.last.progress(234, 1000);
      runs.last.end.completeError(const DirectDownloadHttpFailure(403));
      await pumpEventQueue();
      final failed = jobs().firstWhere((j) => j.id == second);
      expect(failed.phase, DownloadJobPhase.failed);
      expect(failed.httpStatus, 403);
      expect(failed.received, 234);
      expect(failed.error, DownloadJobError.http);
      manager.clearFinished();
      expect(jobs().every((j) => !j.terminal), isTrue);
      expect(manager.retryLink(second), isNull);
      for (final j in jobs().toList()) {
        manager.cancel(j.id);
      }
      await pumpEventQueue();
    },
  );

  test(
    'real HTTP transfers run three at once and serialize same recording publication',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'download-manager-fixture-',
      );
      addTearDown(() => root.delete(recursive: true));
      final store = LocalTrackStore(Directory('${root.path}/assets'));
      final library = FileLibraryRepository(File('${root.path}/library.json'));
      final lists = FilePlaylistRepository(File('${root.path}/lists.json'));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      var started = 0, active = 0, maxActive = 0;
      final media = await File('test/fixtures/local_tone.aac').readAsBytes();
      server.listen((req) async {
        try {
          started++;
          active++;
          if (active > maxActive) maxActive = active;
          await gate.future;
          req.response.contentLength = media.length;
          req.response.add(media);
          await req.response.close();
        } finally {
          active--;
        }
      });
      final container = ProviderContainer(
        overrides: [
          localTrackStoreProvider.overrideWith((_) async => store),
          libraryRepositoryProvider.overrideWithValue(library),
          playlistRepositoryProvider.overrideWithValue(lists),
        ],
      );
      addTearDown(container.dispose);
      final manager = container.read(downloadManagerProvider.notifier);
      await HttpOverrides.runWithHttpOverrides(() async {
        for (final rate in [64, 96, 128, 160]) {
          expect(
            add(
              manager,
              rate,
              link: Uri.http('127.0.0.1:${server.port}', '/file-$rate'),
            ),
            EnqueueDownloadResult.queued,
          );
        }
        await until(() => started >= 3);
        expect(started, 3);
        expect(
          container.read(downloadManagerProvider).last.phase,
          DownloadJobPhase.queued,
        );
        gate.complete();
        await until(
          () =>
              container.read(downloadManagerProvider).every((j) => j.terminal),
        );
      }, _RealHttp());
      final jobs = container.read(downloadManagerProvider);
      expect(
        jobs.map((j) => j.phase),
        everyElement(DownloadJobPhase.completed),
      );
      expect(jobs.map((j) => j.received), everyElement(media.length));
      expect(maxActive, 3);
      final map = container.read(localTrackAttachmentsProvider).requireValue;
      expect(
        offlineAttachmentVersions(map).where((v) => v.slot != null),
        hasLength(4),
      );
      expect((await library.read()).entries, hasLength(1));
      expect(
        map.values.toSet(),
        hasLength(1),
      ); // same bytes, independent qualities
    },
  );

  test(
    'failed collection save retries locally without another HTTP transfer',
    () async {
      final root = await Directory.systemTemp.createTemp('retry-publication-');
      addTearDown(() => root.delete(recursive: true));
      final store = LocalTrackStore(Directory('${root.path}/assets'));
      final library = _FlakyLibrary(File('${root.path}/library.json'));
      final lists = FilePlaylistRepository(File('${root.path}/lists.json'));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final media = await File('test/fixtures/local_tone.aac').readAsBytes();
      var requests = 0;
      server.listen((req) async {
        requests++;
        req.response.contentLength = media.length;
        req.response.add(media);
        await req.response.close();
      });
      final container = ProviderContainer(
        overrides: [
          localTrackStoreProvider.overrideWith((_) async => store),
          libraryRepositoryProvider.overrideWithValue(library),
          playlistRepositoryProvider.overrideWithValue(lists),
        ],
      );
      addTearDown(container.dispose);
      final manager = container.read(downloadManagerProvider.notifier);
      await HttpOverrides.runWithHttpOverrides(() async {
        add(manager, 128, link: Uri.http('127.0.0.1:${server.port}', '/audio'));
        await until(
          () => container.read(downloadManagerProvider).single.terminal,
        );
        final failed = container.read(downloadManagerProvider).single;
        expect(failed.error, DownloadJobError.library);
        expect(manager.canRetrySave(failed.id), isTrue);
        expect((await library.read()).entries, isEmpty);
        expect(
          await store.mediaFor(
            container
                .read(localTrackAttachmentsProvider)
                .requireValue[anchor.key]!,
          ),
          isNotNull,
        );
        expect(
          manager.retryPublication(failed.id),
          EnqueueDownloadResult.queued,
        );
        await until(
          () => container.read(downloadManagerProvider).single.terminal,
        );
      }, _RealHttp());
      expect(
        container.read(downloadManagerProvider).single.phase,
        DownloadJobPhase.completed,
      );
      expect(requests, 1);
      expect((await library.read()).entries, hasLength(1));
    },
  );

  test(
    'collection removed during transfer is re-saved; unavailable native identities are rejected',
    () async {
      final root = await Directory.systemTemp.createTemp('download-ownership-');
      addTearDown(() => root.delete(recursive: true));
      final path = File('${root.path}/library.json');
      final library = FileLibraryRepository(path);
      final lists = FilePlaylistRepository(File('${root.path}/lists.json'));
      final list = await lists.create('Fixture');
      await lists.addTrack(list, item, anchor, enabled: {'YM'});
      final destination = await collectionDownloadDestination(
        item,
        anchor,
        library,
        lists,
      );
      await lists.removeTrack(
        list,
        (await lists.read()).find(list)!.tracks.single.id,
      );
      await destination.ensureSaved();
      expect((await library.read()).entries.single.reference.key, anchor.key);
      await path.writeAsString(
        jsonEncode(
          LibrarySnapshot(
            nextId: 2,
            entries: [
              LibraryEntry(
                id: 1,
                reference: anchor,
                name: 'Invalidated',
                artists: const [],
                addedAt: DateTime.utc(2026),
                nativeId: 'old',
                referenceUnavailable: true,
              ),
            ],
          ).toJson(),
        ),
      );
      await expectLater(
        collectionDownloadDestination(item, anchor, library, lists),
        throwsStateError,
      );
    },
  );

  for (final videoFirst in [false, true]) {
    test(
      'same muxed bytes retain distinct audio/video identities (videoFirst=$videoFirst)',
      () async {
        final root = await Directory.systemTemp.createTemp('mode-assets-');
        addTearDown(() => root.delete(recursive: true));
        final store = LocalTrackStore(root);
        final refs = <bool, String>{};
        for (final mode in [videoFirst, !videoFirst]) {
          final draft = await store.prepare(
            XFile('test/fixtures/local_video_tone.mp4'),
            video: mode,
          );
          try {
            await store.commit(draft);
            refs[mode] = draft.item.links['Local']!;
          } finally {
            await draft.dispose();
          }
        }
        expect(refs[false], isNot(refs[true]));
        expect((await store.tagsFor(refs[false]!))?['video'], isNot(true));
        expect((await store.tagsFor(refs[true]!))?['video'], isTrue);
        expect(
          (await store.mediaFor(refs[false]!))?.path.endsWith('.m4a'),
          isTrue,
        );
        expect(
          (await store.mediaFor(refs[true]!))?.path.endsWith('.mp4'),
          isTrue,
        );
      },
    );
  }

  test('incomplete ADTS header cannot masquerade as audio', () async {
    final root = await Directory.systemTemp.createTemp('invalid-aac-');
    addTearDown(() => root.delete(recursive: true));
    final store = LocalTrackStore(root);
    await expectLater(
      store.prepare(
        XFile.fromData(
          Uint8List.fromList([0xff, 0xf1, 0x50, 0x80]),
          name: 'audio.aac',
        ),
      ),
      throwsA(isA<LocalImportException>()),
    );
    expect(await root.list().toList(), isEmpty);
  });

  test('deletion waits for initial download collection publication', () async {
    final root = await Directory.systemTemp.createTemp('download-delete-race-');
    addTearDown(() => root.delete(recursive: true));
    final store = LocalTrackStore(Directory('${root.path}/assets'));
    final library = _GatedLibrary(File('${root.path}/library.json'));
    addTearDown(() {
      if (!library.release.isCompleted) library.release.complete();
    });
    final lists = FilePlaylistRepository(File('${root.path}/lists.json'));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final media = await File('test/fixtures/local_tone.aac').readAsBytes();
    server.listen((req) async {
      req.response.contentLength = media.length;
      req.response.add(media);
      await req.response.close();
    });
    final container = ProviderContainer(
      overrides: [
        localTrackStoreProvider.overrideWith((_) async => store),
        libraryRepositoryProvider.overrideWithValue(library),
        playlistRepositoryProvider.overrideWithValue(lists),
      ],
    );
    addTearDown(container.dispose);
    final manager = container.read(downloadManagerProvider.notifier);
    await HttpOverrides.runWithHttpOverrides(() async {
      add(manager, 128, link: Uri.http('127.0.0.1:${server.port}', '/audio'));
      await library.entered.future.timeout(const Duration(seconds: 5));
      final attachments = container.read(
        localTrackAttachmentsProvider.notifier,
      );
      final version = offlineAttachmentVersions(
        container.read(localTrackAttachmentsProvider).requireValue,
      ).single;
      var deleted = false;
      final deletion = attachments.deleteVersion(version).then((bytes) {
        deleted = true;
        return bytes;
      });
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(deleted, isFalse);
      expect(await store.mediaFor(version.reference), isNotNull);
      expect(
        container.read(downloadManagerProvider).single.phase,
        DownloadJobPhase.finishing,
      );
      library.release.complete();
      await until(
        () => container.read(downloadManagerProvider).single.terminal,
      );
      expect(
        container.read(downloadManagerProvider).single.phase,
        DownloadJobPhase.completed,
      );
      expect(await deletion, greaterThan(0));
      expect(await store.mediaFor(version.reference), isNull);
      expect((await library.read()).entries.single.reference.key, anchor.key);
    }, _RealHttp());
  });

  test(
    'ADTS headers without payload, with and without CRC, are rejected by both importers',
    () async {
      final root = await Directory.systemTemp.createTemp('aac-header-only-');
      addTearDown(() => root.delete(recursive: true));
      final store = LocalTrackStore(Directory('${root.path}/assets'));
      for (final bytes in [
        [0xff, 0xf1, 0x50, 0x80, 0x00, 0xff, 0xfc],
        [0xff, 0xf0, 0x50, 0x80, 0x01, 0x3f, 0xfc, 0, 0],
      ]) {
        await expectLater(
          store.prepare(
            XFile.fromData(Uint8List.fromList(bytes), name: 'empty.aac'),
          ),
          throwsA(isA<LocalImportException>()),
        );
        final segment = await File(
          '${root.path}/segment.aac',
        ).writeAsBytes(bytes);
        await expectLater(
          HlsMediaProbe().inspect(segment, initialization: false),
          throwsFormatException,
        );
      }
    },
  );

  testWidgets(
    'clear finished preserves recovery and dismissal requires confirmation',
    (tester) async {
      final runs = <_Controlled>[];
      final container = ProviderContainer(
        overrides: [
          qualityDownloadProvider.overrideWithValue(() {
            final run = _Controlled();
            runs.add(run);
            return run;
          }),
        ],
      );
      addTearDown(container.dispose);
      final manager = container.read(downloadManagerProvider.notifier);
      add(manager, 128);
      add(manager, 192);
      runs.first.end.completeError(DownloadLibrarySaveFailed(() async {}));
      runs.last.finish();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const DownloadManagerPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final failed = container.read(downloadManagerProvider).first;
      final l = AppLocalizations.of(
        tester.element(find.byType(DownloadManagerPage)),
      )!;
      expect(manager.canRetrySave(failed.id), isTrue);
      manager.dismiss(failed.id);
      expect(manager.canRetrySave(failed.id), isTrue);
      await tester.tap(find.byTooltip(l.downloadManagerClear));
      await tester.pumpAndSettle();
      expect(container.read(downloadManagerProvider).single.id, failed.id);
      expect(find.byTooltip(l.downloadManagerRetrySave), findsOneWidget);
      await tester.tap(find.byTooltip(l.downloadManagerDismiss));
      await tester.pumpAndSettle();
      expect(find.text(l.downloadManagerDiscardRecovery), findsOneWidget);
      await tester.tap(find.text(l.cancel));
      await tester.pumpAndSettle();
      expect(manager.canRetrySave(failed.id), isTrue);
      await tester.tap(find.byTooltip(l.downloadManagerDismiss));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(TextButton, l.downloadManagerDismiss),
      );
      await tester.pumpAndSettle();
      expect(container.read(downloadManagerProvider), isEmpty);
      expect(manager.hasSaveRecovery(failed.id), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'confirm link opens manager, backing out does not cancel, reopen shows progress',
    (tester) async {
      final runs = <_Controlled>[];
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('downloads-tabs-'),
      ))!;
      addTearDown(() => root.delete(recursive: true));
      final store = LocalTrackStore(Directory('${root.path}/assets'));
      final library = FileLibraryRepository(File('${root.path}/library.json'));
      final lists = FilePlaylistRepository(File('${root.path}/playlists.json'));
      final container = ProviderContainer(
        overrides: [
          localTrackStoreProvider.overrideWith((_) async => store),
          libraryRepositoryProvider.overrideWithValue(library),
          playlistRepositoryProvider.overrideWithValue(lists),
          navigationProvider.overrideWithValue(const TuneHubRouter()),
          qualityDownloadProvider.overrideWithValue(() {
            final run = _Controlled();
            runs.add(run);
            return run;
          }),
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
                body: Column(
                  children: [
                    TextButton(
                      onPressed: () => openQualityDownload(
                        context,
                        item: item,
                        anchor: anchor,
                        slot: slot(128),
                        label: 'AAC 128',
                        initialLink: url(128).toString(),
                      ),
                      child: const Text('Open quality'),
                    ),
                    const DownloadManagerButton(),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open quality'));
      await tester.pumpAndSettle();
      expect(runs, isEmpty);
      await tester.tap(find.widgetWithText(FilledButton, 'Download from link'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(runs, hasLength(1));
      expect(find.text('Downloads'), findsOneWidget);
      expect(find.text('Fixture recording'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.text('Offline storage'));
        await tester.pump();
        for (
          var i = 0;
          i < 300 &&
              find.text('No removable offline versions.').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
      });
      expect(find.text('No removable offline versions.'), findsOneWidget);
      expect(find.text('Fixture recording'), findsNothing);
      expect(runs.single.cancelled, isFalse);
      runs.single.progress(2048, 4096);
      await tester.tap(find.text('Transfers'));
      await tester.pumpAndSettle();
      expect(find.text('50%'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(runs.single.cancelled, isFalse);
      runs.single.progress(4096, 4096);
      await tester.tap(find.byKey(const Key('open-download-manager')));
      await tester.pumpAndSettle();
      expect(find.text('100%'), findsOneWidget);
      runs.single.finish();
      await tester.pumpAndSettle();
      expect(find.text('Completed'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'valid audio survives unusual endpoint and incorrect MIME, full 206 accepted; partial 206 and HTTP errors are typed',
    () async {
      final root = await Directory.systemTemp.createTemp('weird-direct-');
      addTearDown(() => root.delete(recursive: true));
      final store = LocalTrackStore(root);
      final media = await File(
        'test/fixtures/local_audio_tone.m4a',
      ).readAsBytes();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/forbidden') {
          req.response.statusCode = 403;
        } else if (req.uri.path == '/partial') {
          req.response.statusCode = 206;
          req.response.headers.set(
            'content-range',
            'bytes 0-9/${media.length}',
          );
          req.response.contentLength = 10;
          req.response.add(media.take(10).toList());
        } else {
          req.response.statusCode = 206;
          req.response.headers.set(
            'content-range',
            'bytes 0-${media.length - 1}/${media.length}',
          );
          req.response.headers.contentType = ContentType.html;
          req.response.contentLength = media.length;
          req.response.add(media);
        }
        await req.response.close();
      });
      Uri link(String path) =>
          Uri.http('127.0.0.1:${server.port}', path, {'key': 'fixture'});
      Future<LocalTrackDraft> get(String path) =>
          HttpOverrides.runWithHttpOverrides(
            () => DirectMediaDownload().prepare(
              store,
              link(path),
              video: false,
              onProgress: (_, _) {},
            ),
            _RealHttp(),
          );
      final draft = await get('/audio.php');
      try {
        await store.commit(draft);
        final stored = await store.mediaFor(draft.item.links['Local']!);
        expect(stored?.path.endsWith('.m4a'), isTrue);
        expect(await stored!.readAsBytes(), media);
      } finally {
        await draft.dispose();
      }
      await expectLater(
        get('/partial'),
        throwsA(
          isA<DirectDownloadHttpFailure>().having(
            (e) => e.status,
            'status',
            206,
          ),
        ),
      );
      await expectLater(
        get('/forbidden'),
        throwsA(
          isA<DirectDownloadHttpFailure>().having(
            (e) => e.status,
            'status',
            403,
          ),
        ),
      );
    },
  );
}
