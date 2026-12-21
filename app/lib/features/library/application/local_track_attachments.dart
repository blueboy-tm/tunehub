import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/library_entry.dart';
import '../domain/local_track_attachment.dart';
import '../domain/local_track_reference.dart';
import 'local_track_provider.dart';

final localTrackAttachmentsProvider =
    AsyncNotifierProvider<LocalTrackAttachmentController, TrackAttachments>(
      LocalTrackAttachmentController.new,
    );

class LocalTrackAttachmentController extends AsyncNotifier<TrackAttachments> {
  Future<void> _pending = Future.value();

  @override
  Future<TrackAttachments> build() async {
    final store = await ref.watch(localTrackStoreProvider.future);
    return _read(store.root);
  }

  Future<void> attach(LibraryReference anchor, String local) {
    if (anchor.provider == localTrackProvider || localTrackKey(local) == null) {
      throw ArgumentError('An online track and app-owned audio are required');
    }
    return _edit((map) => map[anchor.key] = local, requireFile: local);
  }

  Future<void> detach(LibraryReference anchor) =>
      _edit((map) => map.remove(anchor.key));

  Future<void> _edit(
    void Function(TrackAttachments) apply, {
    String? requireFile,
  }) {
    final action = _pending.then((_) async {
      final store = await ref.read(localTrackStoreProvider.future);
      if (requireFile != null && await store.mediaFor(requireFile) == null) {
        throw StateError('Local attachment is unavailable');
      }
      final map = Map<String, String>.of(await _read(store.root));
      apply(map);
      await store.root.create(recursive: true);
      final stage = await store.root.createTemp('.attachment-');
      try {
        final file = File('${stage.path}/attachments.json');
        await file.writeAsString(jsonEncode(map), flush: true);
        await file.rename(_path(store.root));
      } finally {
        try {
          await stage.delete(recursive: true);
        } on FileSystemException {
          // The atomic rename is already the commit point.
        }
      }
      if (ref.mounted) state = AsyncData(Map.unmodifiable(map));
    });
    _pending = action.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return action;
  }

  static String _path(Directory root) => '${root.path}/attachments.json';

  static Future<TrackAttachments> _read(Directory root) async {
    try {
      final file = File(_path(root));
      if (await file.length() > 4 * 1024 * 1024) {
        throw const FormatException('Invalid attachment store');
      }
      final data = jsonDecode(await file.readAsString());
      if (data is! Map ||
          data.entries.any(
            (e) =>
                e.key is! String ||
                e.value is! String ||
                localTrackKey(e.value as String) == null,
          )) {
        throw const FormatException('Invalid attachment store');
      }
      return Map.unmodifiable(Map<String, String>.from(data));
    } on PathNotFoundException {
      return const {};
    }
  }
}
