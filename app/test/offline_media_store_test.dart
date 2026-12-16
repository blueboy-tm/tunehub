import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/offline_media/data/offline_media_store.dart';
import 'package:tunehub_app/features/offline_media/domain/offline_media.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_core/tunehub_core.dart';

class _Authority implements OfflineAuthority {
  _Authority(this.stream, {this.allowed = true});

  final Stream<List<int>> stream;
  bool allowed;

  @override
  Future<AuthorizedMedia> authorize(OfflineSelection selection) async =>
      AuthorizedMedia(
        bytes: stream,
        length: 4,
        stillAuthorized: () => allowed,
        container: OfflineContainer.mp4,
      );
}

void main() {
  final selection = (
    reference: LibraryReference(
      MusicKind.track,
      'SC',
      'https://soundcloud.com/fixture/track',
    ),
    title: 'Fixture',
    variant: 'audio-high',
    mode: PlaybackMode.audio,
  );
  late Directory parent;
  late OfflineMediaStore store;

  setUp(() async {
    parent = await Directory.systemTemp.createTemp('offline-media-test');
    store = OfflineMediaStore(parent, maximumBytes: 8);
  });
  tearDown(() => parent.delete(recursive: true));

  test(
    'separate authorized qualities publish atomically and survive restart',
    () async {
      final progress = <int>[];
      final a = await store.download(
        selection,
        _Authority(
          Stream.fromIterable([
            [1, 2],
            [3, 4],
          ]),
        ),
        progress: (received, total) => progress.add(received),
      );
      expect(progress, [2, 4]);
      await store.download((
        reference: selection.reference,
        title: selection.title,
        variant: 'video-low',
        mode: PlaybackMode.video,
      ), _Authority(Stream.value([1, 2, 3, 4])));
      final restarted = OfflineMediaStore(parent);
      expect(
        (await restarted.list()).map((asset) => asset.selection.mode).toSet(),
        PlaybackMode.values.toSet(),
      );
      expect(await (await restarted.mediaFor(a.id)).readAsBytes(), [
        1,
        2,
        3,
        4,
      ]);
      await restarted.remove(a.id);
      expect(await restarted.list(), hasLength(1));
    },
  );

  test(
    'cancel discards staging and permits a fresh authorized retry',
    () async {
      final bytes = StreamController<List<int>>();
      final started = Completer<void>();
      final task = store.download(
        selection,
        _Authority(bytes.stream),
        progress: (_, _) => started.complete(),
      );
      final cancelled = expectLater(task, throwsA(isA<OfflineCancelled>()));
      bytes.add([1, 2]);
      await started.future;
      expect(await store.list(), isEmpty);
      store.cancel();
      await cancelled;
      await bytes.close();
      expect(await parent.list().toList(), isEmpty);
      await store.download(selection, _Authority(Stream.value([1, 2, 3, 4])));
      expect(await store.list(), hasLength(1));
    },
  );

  test(
    'refused permission and incomplete media never enter the catalog',
    () async {
      await expectLater(
        store.download(
          selection,
          _Authority(Stream.value([1]), allowed: false),
        ),
        throwsStateError,
      );
      await expectLater(
        store.download(selection, _Authority(Stream.value([1]))),
        throwsStateError,
      );
      expect(await store.list(), isEmpty);
    },
  );
}
