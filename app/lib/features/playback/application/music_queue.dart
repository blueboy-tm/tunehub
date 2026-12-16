import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

enum QueueRepeat { off, all, one }

/// Every occurrence has its own identity, including duplicate playlist tracks.
class QueueEntry {
  const QueueEntry(
    this.id,
    this.item, {
    this.manual = false,
    this.playlistSlot,
  });
  final int id;
  final MusicItem item;
  final bool manual;
  final ({int playlistId, int slotId})? playlistSlot;
}

class MusicQueue {
  MusicQueue({
    this.current,
    this.context,
    Iterable<QueueEntry> previous = const [],
    Iterable<QueueEntry> upcoming = const [],
    this.repeat = QueueRepeat.off,
  }) : previous = List.unmodifiable(previous),
       upcoming = List.unmodifiable(upcoming);
  final QueueEntry? current;
  final String? context;
  final List<QueueEntry> previous, upcoming;
  final QueueRepeat repeat;
}

final musicQueueProvider = NotifierProvider<MusicQueueController, MusicQueue>(
  MusicQueueController.new,
);

/// Session-only sequence. No extraction, provider requests, or persisted URLs.
class MusicQueueController extends Notifier<MusicQueue> {
  int _nextId = 0;
  @override
  MusicQueue build() => MusicQueue();

  QueueEntry _entry(MusicItem item, {bool manual = false}) =>
      QueueEntry(_nextId++, item, manual: manual);

  void start(
    List<MusicItem> items,
    int index, {
    String? context,
    bool shuffle = false,
    int? playlistId,
    List<int>? slotIds,
  }) {
    if (index < 0 ||
        index >= items.length ||
        items[index].kind != MusicKind.track) {
      return;
    }
    assert(playlistId == null || slotIds?.length == items.length);
    QueueEntry occurrence(int i) => QueueEntry(
      _nextId++,
      items[i],
      playlistSlot: playlistId == null || slotIds == null
          ? null
          : (playlistId: playlistId, slotId: slotIds[i]),
    );
    final current = occurrence(index);
    final before = <QueueEntry>[], after = <QueueEntry>[];
    for (final (i, item) in items.indexed) {
      if (i == index || item.kind != MusicKind.track) continue;
      (i < index ? before : after).add(occurrence(i));
    }
    if (shuffle) {
      after.addAll(before);
      before.clear();
      after.shuffle(Random());
    }
    state = MusicQueue(
      current: current,
      context: context,
      previous: before,
      upcoming: [...state.upcoming.where((e) => e.manual), ...after],
      repeat: state.repeat,
    );
  }

  void add(MusicItem item, {bool next = false}) {
    if (item.kind != MusicKind.track) return;
    final entry = _entry(item, manual: true);
    _update(
      upcoming: next ? [entry, ...state.upcoming] : [...state.upcoming, entry],
    );
  }

  void remove(int id) =>
      _update(upcoming: state.upcoming.where((e) => e.id != id));
  void clearUpcoming() => _update(upcoming: const [], repeat: QueueRepeat.off);
  void clear() => state = MusicQueue();
  void setRepeat(QueueRepeat mode) => _update(repeat: mode);

  void reorder(int id, int target) {
    final list = state.upcoming.toList();
    final index = list.indexWhere((e) => e.id == id);
    if (index < 0 || target < 0 || target >= list.length) return;
    list.insert(target, list.removeAt(index));
    _update(upcoming: list);
  }

  void shuffleUpcoming() {
    final auto = state.upcoming.where((e) => !e.manual).toList()
      ..shuffle(Random());
    var i = 0;
    _update(
      upcoming: [for (final e in state.upcoming) e.manual ? e : auto[i++]],
    );
  }

  /// Keep unavailable occurrences visible until advance is requested. Each
  /// advancement is bounded, including repeat-all when every item is disabled.
  QueueEntry? advance(bool Function(MusicItem) eligible, {Set<int> excluded = const {}}) {
    bool allowed(QueueEntry entry) => !excluded.contains(entry.id) && eligible(entry.item);
    var pending = state.upcoming;
    final current = state.current;
    var previous = [...state.previous, ?current];
    var index = pending.indexWhere(allowed);
    if (index < 0 && state.repeat == QueueRepeat.all) {
      index = previous.indexWhere(allowed);
      pending = [...previous, ...pending];
      previous = [];
    }
    if (index < 0) return null;
    final next = pending[index];
    state = MusicQueue(
      current: next,
      context: state.context,
      previous: [...previous, ...pending.take(index)],
      upcoming: pending.skip(index + 1),
      repeat: state.repeat,
    );
    return next;
  }

  QueueEntry? back(bool Function(MusicItem) eligible) {
    final index = state.previous.lastIndexWhere((e) => eligible(e.item));
    if (index < 0) return null;
    final previous = state.previous;
    final next = previous[index];
    state = MusicQueue(
      current: next,
      context: state.context,
      previous: previous.take(index),
      upcoming: [
        ...previous.skip(index + 1),
        if (state.current case final QueueEntry entry) entry,
        ...state.upcoming,
      ],
      repeat: state.repeat,
    );
    return next;
  }

  void _update({Iterable<QueueEntry>? upcoming, QueueRepeat? repeat}) {
    state = MusicQueue(
      current: state.current,
      context: state.context,
      previous: state.previous,
      upcoming: upcoming ?? state.upcoming,
      repeat: repeat ?? state.repeat,
    );
  }
}
