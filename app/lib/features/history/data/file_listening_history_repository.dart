import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:tunehub_core/tunehub_core.dart';

import '../domain/listening_event.dart';
import '../domain/listening_history_repository.dart';

/// Independent, versioned, bounded personal history. A single process owns
/// this file; writes are serialized and committed through same-directory rename.
class FileListeningHistoryRepository implements ListeningHistoryRepository {
  final File file;
  final DateTime Function() _clock;
  final _changes = StreamController<void>.broadcast();
  Future<void> _pending = Future.value();
  int _revision = 0;

  FileListeningHistoryRepository(this.file, {DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  @override
  int get revision => _revision;

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final operation = _pending.then((_) => action());
    _pending = operation.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return operation;
  }

  Future<ListeningHistory> _load() async {
    if (!await file.exists()) return ListeningHistory([]);
    try {
      return ListeningHistory.fromJson(Json.from(jsonDecode(await file.readAsString()) as Map));
    } on FormatException {
      throw const FormatException('Invalid or unsupported listening history');
    } on TypeError {
      throw const FormatException('Invalid or unsupported listening history');
    } on ArgumentError {
      throw const FormatException('Invalid or unsupported listening history');
    }
  }

  Future<void> _write(ListeningHistory history) async {
    await file.parent.create(recursive: true);
    final temp = await file.parent.createTemp('.listening-history-write-');
    try {
      final staged = File('${temp.path}${Platform.pathSeparator}history.json');
      await staged.writeAsString(jsonEncode(history.toJson()), flush: true);
      await staged.rename(file.absolute.path);
    } finally {
      await temp.delete(recursive: true);
    }
    _changes.add(null);
  }

  @override
  Future<ListeningHistory> read() => _enqueue(() async {
    final before = await _load();
    final after = before.retained(_clock().toUtc());
    if (before.events.length != after.events.length) await _write(after);
    return after;
  });

  @override
  Stream<ListeningHistory> watch() => Stream.multi((controller) {
    var active = true;
    void refresh() {
      unawaited(read().then<void>((history) {
        if (active) controller.add(history);
      }, onError: (Object error, StackTrace stack) {
        if (active) controller.addError(error, stack);
      }));
    }
    final subscription = _changes.stream.listen((_) => refresh());
    controller.onCancel = () async {
      active = false;
      await subscription.cancel();
    };
    refresh();
  });

  @override
  Future<void> record(ListeningEvent event, {required int revision}) => _enqueue(() async {
    if (revision != _revision) return;
    final before = await _load();
    final old = before.events.where((e) => e.id == event.id).firstOrNull;
    if (old != null && (old.reference.key != event.reference.key ||
        old.startedAt != event.startedAt)) {
      throw StateError('Conflicting listening session');
    }
    if (old != null && (event.listenedMs <= old.listenedMs ||
        event.lastPlayedAt.isBefore(old.lastPlayedAt))) {
      return;
    }
    final after = ListeningHistory([
      ...before.events.where((e) => e.id != event.id), event,
    ]).retained(_clock().toUtc());
    if (revision == _revision) await _write(after);
  });

  @override
  Future<void> clear() {
    _revision++;
    // Explicit destructive action may clear unreadable history as well.
    return _enqueue(() => _write(ListeningHistory([])));
  }
}
