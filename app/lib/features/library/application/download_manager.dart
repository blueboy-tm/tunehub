import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../data/direct_media_download.dart';
import '../data/local_track_store.dart';
import '../domain/library_entry.dart';
import '../domain/local_track_attachment.dart';
import 'download_quality_attachment.dart';
import 'local_track_attachments.dart';

enum DownloadJobPhase {
  queued,
  downloading,
  cancelling,
  finishing,
  completed,
  failed,
  cancelled,
}

enum DownloadJobError {
  http,
  network,
  unsupported,
  tooLarge,
  storage,
  library,
  unknown,
}

class DownloadJob {
  const DownloadJob({
    required this.id,
    required this.title,
    required this.label,
    this.phase = DownloadJobPhase.queued,
    this.received = 0,
    this.total,
    this.chunksDone = 0,
    this.chunksTotal,
    this.speed = 0,
    this.error,
    this.httpStatus,
  });
  final int id;
  final String title, label;
  final DownloadJobPhase phase;
  final int received, chunksDone;
  final int? total, chunksTotal, httpStatus;
  final double speed;
  final DownloadJobError? error;

  bool get terminal => const {
    DownloadJobPhase.completed,
    DownloadJobPhase.failed,
    DownloadJobPhase.cancelled,
  }.contains(phase);
  bool get canCancel =>
      phase == DownloadJobPhase.queued || phase == DownloadJobPhase.downloading;
  bool get canRetry =>
      phase == DownloadJobPhase.failed || phase == DownloadJobPhase.cancelled;
  double? get progress => phase == DownloadJobPhase.completed
      ? 1
      : chunksTotal != null && chunksTotal! > 0
      ? (chunksDone / chunksTotal!).clamp(0.0, 1.0).toDouble()
      : total != null && total! > 0
      ? (received / total!).clamp(0.0, 1.0).toDouble()
      : null;

  DownloadJob update({
    DownloadJobPhase? phase,
    int? received,
    int? total,
    int? chunksDone,
    int? chunksTotal,
    double? speed,
    DownloadJobError? error,
    int? httpStatus,
  }) => DownloadJob(
    id: id,
    title: title,
    label: label,
    phase: phase ?? this.phase,
    received: received ?? this.received,
    total: total ?? this.total,
    chunksDone: chunksDone ?? this.chunksDone,
    chunksTotal: chunksTotal ?? this.chunksTotal,
    speed: speed ?? this.speed,
    error: error ?? this.error,
    httpStatus: httpStatus ?? this.httpStatus,
  );
  DownloadJob reset() => DownloadJob(id: id, title: title, label: label);
}

class _DownloadSpec {
  const _DownloadSpec(this.url, this.item, this.anchor, this.slot);
  final Uri url;
  final MusicItem item;
  final LibraryReference anchor;
  final AttachmentQualitySlot slot;
  _DownloadSpec withUrl(Uri next) => _DownloadSpec(next, item, anchor, slot);
}

enum EnqueueDownloadResult { queued, duplicate, full, invalid }

/// In-memory application-scoped queue. URLs never enter public state, logs or
/// durable storage. Navigation does not cancel jobs. OS suspension/termination
/// may interrupt transfers; this is not a native background download service.
final downloadManagerProvider =
    NotifierProvider<DownloadManagerController, List<DownloadJob>>(
      DownloadManagerController.new,
    );

class DownloadManagerController extends Notifier<List<DownloadJob>> {
  static const maxConcurrent = 3;
  static const maxPending = 24;
  static const maxHistory = 80;
  final _specs = <int, _DownloadSpec>{};
  final _running = <int, QualityDownload?>{};
  final _saveRecoveries = <int, Future<void> Function()>{};
  final _clocks = <int, Stopwatch>{};
  final _lastUpdate = <int, int>{};
  final _lastTransfer = <int, (int, int?)>{};
  int _epoch = 0;
  int _nextId = 0;
  bool _disposed = false;

  @override
  List<DownloadJob> build() {
    _disposed = false;
    _epoch++;
    ref.onDispose(() {
      _disposed = true;
      for (final task in _running.values) {
        task?.cancel();
      }
      _specs.clear();
      _clocks.clear();
      _lastUpdate.clear();
      _lastTransfer.clear();
      _running.clear();
      _saveRecoveries.clear();
      _epoch++;
    });
    return const [];
  }

  DownloadJob? _job(int id) => state.where((j) => j.id == id).firstOrNull;

  void _change(int id, DownloadJob Function(DownloadJob) change) {
    if (_disposed || !ref.mounted) return;
    state = List.unmodifiable([
      for (final j in state)
        if (j.id == id) change(j) else j,
    ]);
  }

  bool _duplicate(AttachmentQualitySlot slot, {int? except}) => state.any(
    (j) => !j.terminal && j.id != except && _specs[j.id]?.slot.id == slot.id,
  );

  EnqueueDownloadResult enqueue({
    required Uri url,
    required MusicItem item,
    required LibraryReference anchor,
    required AttachmentQualitySlot slot,
    required String label,
  }) {
    if (!DirectMediaDownload.validUri(url) ||
        !attachmentAnchors(item).any((a) => a.key == anchor.key) ||
        !attachmentAnchors(
          item,
        ).any((a) => a.provider == slot.provider && a.url == slot.page) ||
        slot.id.length > 512 ||
        !const {'audio', 'video'}.contains(slot.mode)) {
      return EnqueueDownloadResult.invalid;
    }
    if (_duplicate(slot)) return EnqueueDownloadResult.duplicate;
    if (state.where((j) => !j.terminal).length >= maxPending) {
      return EnqueueDownloadResult.full;
    }
    while (state.length >= maxHistory) {
      final old = state
          .where((j) => j.terminal && !_saveRecoveries.containsKey(j.id))
          .firstOrNull;
      if (old == null) return EnqueueDownloadResult.full;
      dismiss(old.id);
    }
    final id = ++_nextId;
    _specs[id] = _DownloadSpec(url, item, anchor, slot);
    state = List.unmodifiable([
      ...state,
      DownloadJob(id: id, title: item.name, label: label),
    ]);
    _pump();
    return EnqueueDownloadResult.queued;
  }

  /// Only used to prefill the user's explicit retry dialog.
  Uri? retryLink(int id) => _job(id)?.canRetry == true ? _specs[id]?.url : null;
  bool hasSaveRecovery(int id) => _saveRecoveries.containsKey(id);
  bool canRetrySave(int id) =>
      _job(id)?.canRetry == true && _saveRecoveries.containsKey(id);
  EnqueueDownloadResult retryPublication(int id) {
    final url = retryLink(id);
    if (url == null || !canRetrySave(id)) return EnqueueDownloadResult.invalid;
    return retry(id, url);
  }

  EnqueueDownloadResult retry(int id, Uri url) {
    final job = _job(id), spec = _specs[id];
    if (job == null ||
        !job.canRetry ||
        spec == null ||
        !DirectMediaDownload.validUri(url)) {
      return EnqueueDownloadResult.invalid;
    }
    if (_duplicate(spec.slot, except: id)) {
      return EnqueueDownloadResult.duplicate;
    }
    if (state.where((j) => !j.terminal).length >= maxPending) {
      return EnqueueDownloadResult.full;
    }
    _specs[id] = spec.withUrl(url);
    final recover = _saveRecoveries.containsKey(id);
    state = List.unmodifiable([
      ...state.where((j) => j.id != id),
      recover
          ? DownloadJob(
              id: job.id,
              title: job.title,
              label: job.label,
              received: job.received,
              total: job.total,
              chunksDone: job.chunksDone,
              chunksTotal: job.chunksTotal,
            )
          : job.reset(),
    ]);
    _pump();
    return EnqueueDownloadResult.queued;
  }

  void cancel(int id) {
    final job = _job(id);
    if (job?.phase == DownloadJobPhase.queued) {
      _change(id, (j) => j.update(phase: DownloadJobPhase.cancelled));
      _pump();
    } else if (job?.phase == DownloadJobPhase.downloading) {
      _change(
        id,
        (j) => j.update(phase: DownloadJobPhase.cancelling, speed: 0),
      );
      _running[id]?.cancel();
    }
  }

  void dismiss(int id, {bool discardRecovery = false}) {
    if (_job(id)?.terminal != true ||
        (_saveRecoveries.containsKey(id) && !discardRecovery)) {
      return;
    }
    _specs.remove(id);
    _saveRecoveries.remove(id);
    state = List.unmodifiable(state.where((j) => j.id != id));
  }

  void clearFinished() {
    final removable = state
        .where((j) => j.terminal && !_saveRecoveries.containsKey(j.id))
        .map((j) => j.id)
        .toSet();
    for (final id in removable) {
      _specs.remove(id);
    }
    state = List.unmodifiable(state.where((j) => !removable.contains(j.id)));
  }

  void _pump() {
    if (_disposed || !ref.mounted) return;
    while (_running.length < maxConcurrent) {
      final job = state
          .where((j) => j.phase == DownloadJobPhase.queued)
          .firstOrNull;
      if (job == null) return;
      final spec = _specs[job.id];
      if (spec == null) {
        _change(
          job.id,
          (j) => j.update(
            phase: DownloadJobPhase.failed,
            error: DownloadJobError.unknown,
          ),
        );
        continue;
      }
      final QualityDownload? task;
      final recovery = _saveRecoveries[job.id];
      try {
        task = recovery == null ? ref.read(qualityDownloadProvider)() : null;
      } catch (_) {
        _change(
          job.id,
          (j) => j.update(
            phase: DownloadJobPhase.failed,
            error: DownloadJobError.unknown,
          ),
        );
        continue;
      }
      _running[job.id] = task;
      _clocks[job.id] = Stopwatch()..start();
      _lastUpdate[job.id] = 0;
      _change(
        job.id,
        (j) => j.update(
          phase: recovery == null
              ? DownloadJobPhase.downloading
              : DownloadJobPhase.finishing,
        ),
      );
      unawaited(_run(job.id, task, spec, _epoch, recovery));
    }
  }

  Future<void> _run(
    int id,
    QualityDownload? task,
    _DownloadSpec spec,
    int epoch,
    Future<void> Function()? recovery,
  ) async {
    bool current() =>
        !_disposed &&
        ref.mounted &&
        epoch == _epoch &&
        _running.containsKey(id) &&
        identical(_running[id], task);
    try {
      if (recovery != null) {
        await recovery();
      } else {
        await task!.run(
          url: spec.url,
          item: spec.item,
          anchor: spec.anchor,
          slot: spec.slot,
          onProgress: (received, total) {
            if (!current() || _job(id)?.phase != DownloadJobPhase.downloading) {
              return;
            }
            _lastTransfer[id] = (received, total);
            final ms = _clocks[id]?.elapsedMilliseconds ?? 0;
            if (ms - (_lastUpdate[id] ?? 0) < 120 &&
                received != total &&
                received != 0) {
              return;
            }
            _lastUpdate[id] = ms;
            _change(
              id,
              (j) => j.update(
                received: received,
                total: total,
                speed: ms > 0 ? received * 1000 / ms : 0,
              ),
            );
          },
          onChunks: (done, total) {
            if (!current() || _job(id)?.phase != DownloadJobPhase.downloading) {
              return;
            }
            _change(id, (j) => j.update(chunksDone: done, chunksTotal: total));
          },
          onFinishing: () {
            if (!current()) return;
            final bytes = _lastTransfer[id];
            _change(
              id,
              (j) => j.update(
                phase: DownloadJobPhase.finishing,
                received: bytes?.$1,
                total: bytes?.$2,
                speed: 0,
              ),
            );
          },
        );
      }
      if (current()) {
        _change(
          id,
          (j) => j.update(phase: DownloadJobPhase.completed, speed: 0),
        );
        _specs.remove(id);
        _saveRecoveries.remove(id);
      }
    } catch (error) {
      if (current()) {
        final cancelled =
            error is DownloadCancelled ||
            _job(id)?.phase == DownloadJobPhase.cancelling;
        final last = _lastTransfer[id];
        if (error is DownloadLibrarySaveFailed && error.retrySave != null) {
          _saveRecoveries[id] = error.retrySave!;
        } else {
          _saveRecoveries.remove(id);
        }
        final category = switch (error) {
          DirectDownloadHttpFailure() => DownloadJobError.http,
          TimeoutException() ||
          SocketException() ||
          HttpException() ||
          HandshakeException() => DownloadJobError.network,
          LocalImportException(issue: LocalImportIssue.tooLarge) =>
            DownloadJobError.tooLarge,
          LocalImportException(issue: LocalImportIssue.unsupported) ||
          FormatException() => DownloadJobError.unsupported,
          LocalImportException(issue: LocalImportIssue.readFailed) ||
          FileSystemException() ||
          LocalQualityNoLongerAvailable() => DownloadJobError.storage,
          DownloadLibrarySaveFailed() => DownloadJobError.library,
          _ => DownloadJobError.unknown,
        };
        _change(
          id,
          (j) => j.update(
            phase: cancelled
                ? DownloadJobPhase.cancelled
                : DownloadJobPhase.failed,
            received: last?.$1,
            total: last?.$2,
            speed: 0,
            error: cancelled ? null : category,
            httpStatus: error is DirectDownloadHttpFailure
                ? error.status
                : null,
          ),
        );
      }
    } finally {
      if (current()) {
        _running.remove(id);
        _clocks.remove(id);
        _lastUpdate.remove(id);
        _lastTransfer.remove(id);
        _pump();
      }
    }
  }
}
