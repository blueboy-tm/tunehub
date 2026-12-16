import 'dart:async';
import 'dart:math';

import 'package:tunehub_core/tunehub_core.dart';

import '../../library/domain/library_entry.dart';
import '../../playback/domain/playback_backend.dart';
import '../domain/listening_event.dart';
import '../domain/listening_history_repository.dart';

/// Conservative progress accounting. Called only for the committed backend,
/// never for staged players, browsing, extraction or a candidate probe.
class ListeningRecorder {
  final ListeningHistoryRepository repository;
  final Duration Function() _elapsed;
  final DateTime Function() _clock;
  final String Function() _newId;
  final void Function(Object, StackTrace) _onError;
  static const _maxGapMs = 5000;
  static const _checkpointMs = 15000;
  int _revision;
  bool _session = false;
  bool _suspended = false;
  Object? _backend;
  Duration? _position, _sampleTime;
  LibraryReference? _reference;
  String? _title, _id;
  List<String> _artists = const [];
  DateTime? _startedAt, _lastPlayedAt;
  int _listenedMs = 0, _persistedMs = 0;

  ListeningRecorder(this.repository, {Duration Function()? elapsed,
    DateTime Function()? clock, String Function()? newId,
    void Function(Object, StackTrace)? onError})
      : _elapsed = elapsed ?? _monotonicClock(), _clock = clock ?? DateTime.now,
        _newId = newId ?? _randomId, _onError = onError ?? _ignoreError,
        _revision = repository.revision;

  static Duration Function() _monotonicClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  static String _randomId() {
    final random = Random.secure();
    return List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  static void _ignoreError(Object _, StackTrace _) {}

  void _reset() {
    _backend = null;
    _position = _sampleTime = null;
    _reference = null;
    _title = _id = null;
    _artists = const [];
    _startedAt = _lastPlayedAt = null;
    _listenedMs = _persistedMs = 0;
    _suspended = false;
  }

  void _checkRevision() {
    if (_revision != repository.revision) {
      final suspended = _suspended;
      _reset();
      _suspended = suspended;
      _revision = repository.revision;
    }
  }

  /// New explicit play/replay. Internal fallback of the same recording calls
  /// discontinuity instead, so a format/source switch cannot create a play.
  void begin() {
    end();
    _session = true;
  }

  void discontinuity() {
    _checkRevision();
    _position = _sampleTime = null;
    _flush();
  }

  void suspend() {
    discontinuity();
    _suspended = true;
  }

  void resume() {
    _suspended = false;
    discontinuity();
  }

  void end() {
    _checkRevision();
    _flush();
    _reset();
    _session = false;
  }

  void sample(PlaybackRequest request, PlaybackSnapshot snapshot, Object backend,
      {required bool enabled}) {
    if (!_session) return;
    _checkRevision();
    if (snapshot.completed) {
      // A replay after completion starts with a fresh baseline.
      begin();
      return;
    }
    if (_suspended || !enabled || !snapshot.ready || !snapshot.playing || snapshot.buffering) {
      discontinuity();
      return;
    }
    if (request.item.kind != MusicKind.track ||
        !const {'SC', 'Y', 'YM'}.contains(request.source.provider) ||
        request.item.links[request.source.provider] != request.source.url) {
      discontinuity();
      return;
    }
    LibraryReference reference;
    try {
      reference = LibraryReference(MusicKind.track, request.source.provider, request.source.url);
    } on FormatException {
      discontinuity();
      return;
    }
    final now = _elapsed();
    final position = snapshot.position;
    if (!identical(backend, _backend)) {
      discontinuity();
      _backend = backend;
    }
    final previous = _position, previousTime = _sampleTime;
    // Repeated status notifications at the same position are not progress.
    if (previous == position) return;
    _position = position;
    _sampleTime = now;
    if (previous == null || previousTime == null) return;
    final delta = (position - previous).inMilliseconds;
    final wall = (now - previousTime).inMilliseconds;
    // Ignore seeks, long gaps, backwards jumps and impossible speed. Count
    // no more than observed elapsed time. Short scheduling jitter is allowed.
    if (delta <= 0 || wall <= 0 || wall > _maxGapMs || delta > wall + 250) return;
    final credit = min(delta, wall);
    if (credit <= 0 || request.item.name.trim().isEmpty) return;
    final stamp = _clock().toUtc();
    _reference ??= reference;
    _title ??= request.item.name;
    if (_startedAt == null) {
      _artists = List.of(request.item.artists);
      _startedAt = stamp.subtract(Duration(milliseconds: credit));
    }
    _lastPlayedAt = _lastPlayedAt == null || stamp.isAfter(_lastPlayedAt!)
        ? stamp : _lastPlayedAt;
    _listenedMs += credit;
    if (_listenedMs >= ListeningEvent.minimumMs &&
        (_persistedMs == 0 || _listenedMs - _persistedMs >= _checkpointMs)) {
      _flush();
    }
  }

  void _flush() {
    if (_listenedMs < ListeningEvent.minimumMs || _listenedMs <= _persistedMs) return;
    try {
      final event = ListeningEvent(id: _id ??= _newId(), reference: _reference!,
          title: _title!, artists: _artists, startedAt: _startedAt!,
          lastPlayedAt: _lastPlayedAt!, listenedMs: _listenedMs);
      // No awaited I/O in the playback path. Failure is reported safely and
      // does not stop playback; later progress may checkpoint again.
      final revision = _revision;
      final id = _id;
      _persistedMs = _listenedMs;
      unawaited(repository.record(event, revision: revision).catchError((Object error, StackTrace stack) {
        if (_revision == revision && _id == id) _persistedMs = 0;
        _onError(error, stack);
      }));
    } catch (error, stack) {
      _onError(error, stack);
    }
  }
}
