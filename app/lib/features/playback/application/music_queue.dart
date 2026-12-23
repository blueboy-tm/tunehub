import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'playback_selection.dart' show sharesPlaybackIdentity;

enum QueueRepeat { off, all, one }

enum QueueRecommendationStatus {
  idle,
  loading,
  empty,
  limited,
  ready,
  unavailable,
}

/// Every occurrence has its own identity, including duplicate playlist tracks.
class QueueEntry {
  const QueueEntry(
    this.id,
    this.item, {
    this.manual = false,
    this.recommended = false,
    this.playlistSlot,
  });
  final int id;
  final MusicItem item;
  final bool manual, recommended;
  final ({int playlistId, int slotId})? playlistSlot;
}

class MusicQueue {
  MusicQueue({
    this.current,
    this.context,
    Iterable<QueueEntry> previous = const [],
    Iterable<QueueEntry> upcoming = const [],
    this.repeat = QueueRepeat.off,
    this.autoplay = false,
    this.autoplaySuppressed = false,
    this.autoplayEpoch = 0,
    this.recommendationStatus = QueueRecommendationStatus.idle,
    Iterable<MusicItem> dismissed = const [],
  }) : dismissed = List.unmodifiable(dismissed),
       previous = List.unmodifiable(previous),
       upcoming = List.unmodifiable(upcoming);
  final QueueEntry? current;
  final String? context;
  final List<QueueEntry> previous, upcoming;
  final QueueRepeat repeat;
  final bool autoplay, autoplaySuppressed;
  final int autoplayEpoch;
  final QueueRecommendationStatus recommendationStatus;
  final List<MusicItem> dismissed;
  bool get mayRecommend =>
      autoplay &&
      !autoplaySuppressed &&
      current != null &&
      repeat == QueueRepeat.off;
}

final musicQueueProvider = NotifierProvider<MusicQueueController, MusicQueue>(
  MusicQueueController.new,
);

/// Session-only sequence. No extraction, provider requests, or persisted URLs.
class MusicQueueController extends Notifier<MusicQueue> {
  int _nextId = 0;
  @override
  MusicQueue build() => MusicQueue();

  QueueEntry _entry(
    MusicItem item, {
    bool manual = false,
    bool recommended = false,
  }) => QueueEntry(_nextId++, item, manual: manual, recommended: recommended);

  void start(
    List<MusicItem> items,
    int index, {
    String? context,
    bool shuffle = false,
    bool radio = false,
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
      autoplay: radio,
      autoplayEpoch: state.autoplayEpoch + 1,
    );
  }

  void add(MusicItem item, {bool next = false}) {
    if (item.kind != MusicKind.track) return;
    final entry = _entry(item, manual: true);
    _update(
      upcoming: next
          ? [entry, ...state.upcoming]
          : [
              ...state.upcoming.where((e) => !e.recommended),
              entry,
              ...state.upcoming.where((e) => e.recommended),
            ],
    );
  }

  void remove(int id) {
    final entry = state.upcoming.where((e) => e.id == id).firstOrNull;
    _update(
      upcoming: state.upcoming.where((e) => e.id != id),
      dismissed: entry?.recommended == true
          ? [
              ...state.dismissed,
              entry!.item,
            ].reversed.take(100).toList().reversed
          : null,
    );
  }

  void clearUpcoming() => _update(
    upcoming: const [],
    repeat: QueueRepeat.off,
    autoplaySuppressed: true,
    autoplayEpoch: state.autoplayEpoch + 1,
  );
  void clear() => state = MusicQueue(
    autoplayEpoch: state.autoplayEpoch + 1,
  );
  void setRepeat(QueueRepeat mode) => _update(
    repeat: mode,
    upcoming: mode == QueueRepeat.off
        ? null
        : state.upcoming.where((e) => !e.recommended),
    autoplayEpoch: state.autoplayEpoch + 1,
  );

  /// Convert the current occurrence into an explicit track-radio context.
  void startCurrentRadio() {
    if (state.current == null) return;
    state = MusicQueue(
      current: state.current,
      upcoming: state.upcoming.where((entry) => entry.manual),
      autoplay: true,
      autoplayEpoch: state.autoplayEpoch + 1,
    );
  }

  void retryRecommendations() {
    if (state.mayRecommend &&
        state.recommendationStatus == QueueRecommendationStatus.unavailable) {
      _update(autoplayEpoch: state.autoplayEpoch + 1);
    }
  }

  void setRecommendationStatus(
    QueueRecommendationStatus status, {
    required int epoch,
    required int currentId,
  }) {
    if (state.mayRecommend &&
        state.autoplayEpoch == epoch &&
        state.current?.id == currentId) {
      _update(recommendationStatus: status);
    }
  }

  void appendRecommended(
    Iterable<MusicItem> items, {
    required int epoch,
    required int currentId,
  }) {
    if (!state.mayRecommend ||
        state.autoplayEpoch != epoch ||
        state.current?.id != currentId) {
      return;
    }
    final existing = [
      ...state.dismissed,
      if (state.current case final entry?) entry.item,
      ...state.previous.map((e) => e.item),
      ...state.upcoming.map((e) => e.item),
    ];
    final added = <QueueEntry>[];
    final capacity = 5 - state.upcoming.where((e) => e.recommended).length;
    for (final item in items) {
      if (added.length >= capacity) break;
      if (item.kind != MusicKind.track ||
          const {
            'genreRadio',
            'artistRadio',
          }.contains(item.source['recommendation_evidence']) ||
          existing.any(
            (e) =>
                sharesPlaybackIdentity(e, item) ||
                (e.artists.isNotEmpty &&
                    item.artists.isNotEmpty &&
                    norm(e.name) == norm(item.name) &&
                    norm(e.artists.first) == norm(item.artists.first)),
          )) {
        continue;
      }
      added.add(_entry(item, recommended: true));
      existing.add(item);
    }
    if (added.isNotEmpty) _update(upcoming: [...state.upcoming, ...added]);
  }

  void reorder(int id, int target) {
    final list = state.upcoming.toList();
    final index = list.indexWhere((e) => e.id == id);
    if (index < 0 || target < 0 || target >= list.length) return;
    final entry = list.removeAt(index);
    final explicitCount = list.where((e) => !e.recommended).length;
    if (entry.recommended && target < explicitCount) {
      list.insert(
        target,
        QueueEntry(
          entry.id,
          entry.item,
          manual: true,
          playlistSlot: entry.playlistSlot,
        ),
      );
    } else {
      list.insert(
        entry.recommended ? target : target.clamp(0, explicitCount),
        entry,
      );
    }
    _update(upcoming: list);
  }

  void shuffleUpcoming() {
    final auto =
        state.upcoming.where((e) => !e.manual && !e.recommended).toList()
          ..shuffle(Random());
    var i = 0;
    _update(
      upcoming: [
        for (final e in state.upcoming)
          e.manual || e.recommended ? e : auto[i++],
      ],
    );
  }

  /// Keep unavailable occurrences visible until advance is requested. Each
  /// advancement is bounded, including repeat-all when every item is disabled.
  QueueEntry? advance(
    bool Function(MusicItem) eligible, {
    Set<int> excluded = const {},
  }) {
    bool allowed(QueueEntry entry) =>
        !excluded.contains(entry.id) && eligible(entry.item);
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
      autoplay: state.autoplay,
      autoplaySuppressed: state.autoplaySuppressed,
      autoplayEpoch: state.autoplayEpoch,
      dismissed: state.dismissed,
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
      autoplay: state.autoplay,
      autoplaySuppressed: state.autoplaySuppressed,
      autoplayEpoch: state.autoplayEpoch,
      dismissed: state.dismissed,
    );
    return next;
  }

  void _update({
    Iterable<QueueEntry>? upcoming,
    QueueRepeat? repeat,
    bool? autoplaySuppressed,
    int? autoplayEpoch,
    QueueRecommendationStatus? recommendationStatus,
    Iterable<MusicItem>? dismissed,
  }) {
    state = MusicQueue(
      current: state.current,
      context: state.context,
      previous: state.previous,
      upcoming: upcoming ?? state.upcoming,
      repeat: repeat ?? state.repeat,
      autoplay: state.autoplay,
      autoplaySuppressed: autoplaySuppressed ?? state.autoplaySuppressed,
      autoplayEpoch: autoplayEpoch ?? state.autoplayEpoch,
      recommendationStatus:
          recommendationStatus ??
          (autoplayEpoch != null
              ? QueueRecommendationStatus.idle
              : state.recommendationStatus),
      dismissed: dismissed ?? state.dismissed,
    );
  }
}
