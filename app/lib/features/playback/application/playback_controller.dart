import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import '../../../core/diagnostics/debug_diagnostics.dart';
import '../../media_extraction/application/media_extraction_provider.dart';
import '../../media_extraction/application/media_extractor.dart';
import '../../media_extraction/domain/extracted_media.dart';
import '../data/media_kit_playback.dart';
import '../domain/playback_backend.dart';
import 'background_playback.dart';
import 'playback_diagnostics.dart';
import 'playback_selection.dart';
import 'playback_discovery.dart';
import 'playback_startup_protection.dart';
import 'quality_preferences.dart';
import '../domain/quality_policy.dart';
import '../../discovery/application/detail_entry.dart';
import '../../history/application/listening_history_controller.dart';
import '../../history/application/listening_recorder.dart';
import '../../library/application/local_track_provider.dart';
import '../../library/application/local_track_attachments.dart';
import '../../library/domain/local_track_attachment.dart';
import '../../library/domain/local_track_reference.dart';
import 'music_queue.dart';
import '../../recommendations/application/related_tracks.dart';
import '../../../core/provider_policy/provider_selection.dart';

typedef ResolvePlayback =
    Future<ExtractedMedia> Function(PlaybackSource source);
final playbackResolverProvider = Provider<ResolvePlayback>((ref) {
  return (source) async {
    if (source.provider != localTrackProvider) {
      return ref.read(mediaExtractorProvider).extractUrl(source.url, provider: source.provider);
    }
    final store = await ref.read(localTrackStoreProvider.future);
    final file = await store.mediaFor(source.url);
    if (file == null) throw const ExtractionException('local_file_missing');
    final tags = await store.tagsFor(source.url);
    final durationMs = tags?['duration_ms'];
    final duration = durationMs is int && durationMs > 0 ? durationMs : null;
    final ext = file.uri.pathSegments.last.split('.').last;
    if (tags?['video'] == true) {
      return ExtractedMedia.localFormats([MediaFormat.localVideo(file, ext, tags!['height'] as int?, reference: source.url, hasAudio: tags['has_audio'] != false, durationMs: duration)]);
    }
    final bitrate = tags?['bitrate'];
    return ExtractedMedia.localFormats([MediaFormat.localAudio(file, ext,
        reference: source.url, durationMs: duration, bitrate: bitrate is num && bitrate > 0 ? bitrate / 1000 : null)]);
  };
});
final playbackBackendFactoryProvider = Provider<PlaybackBackend Function()>(
  (ref) => MediaKitPlayback.new,
);
final playbackControllerProvider =
    NotifierProvider<PlaybackController, PlaybackView>(PlaybackController.new);

final playbackVideoControllerProvider = Provider<VideoController?>((ref) {
  // Local video can be the first rendition, before a native backend exists.
  // Observe the phase as well so the surface resolves after initial open.
  final display = ref.watch(
    playbackControllerProvider.select((view) => (view.quality, view.phase)),
  );
  if (display.$1?.mode != PlaybackMode.video) return null;
  final backend = ref.read(playbackControllerProvider.notifier)._backend;
  return backend is MediaKitPlayback ? backend.videoController : null;
});

/// One audible backend and at most one extraction in flight. A quality
/// switch stages a muted backend until it can take over.
class PlaybackController extends Notifier<PlaybackView> {
  Future<void> _tail = Future.value();
  int _generation = 0;
  bool _disposed = false;
  bool _videoForeground = true;

  Future<void> setVideoForeground(bool visible) {
    if (_disposed || _videoForeground == visible) return Future.value();
    _videoForeground = visible;
    final generation = _generation;
    return _enqueue(() async {
      if (!_current(generation)) return;
      final backend = _backend;
      if (backend != null && state.quality?.mode == PlaybackMode.video) {
        await _syncVideoRendering(backend, PlaybackMode.video);
      }
    });
  }

  Future<void> _syncVideoRendering(PlaybackBackend backend, PlaybackMode mode) async {
    if (mode != PlaybackMode.video || backend is! VideoRenderingBackend) return;
    try {
      await backend.setVideoRendering(_videoForeground);
    } catch (error, stack) {
      // Optional rendering optimization cannot destroy a working audio session.
      debugDiagnosticError('playback.video_visibility', error, stack, category: 'player_error');
    }
  }
  PlaybackBackend? _backend;
  final _backendLocalAssets = <PlaybackBackend, Set<String>>{};

  bool localAssetInUse(String reference) =>
      _backendLocalAssets.values.any((assets) => assets.contains(reference));

  void _reserveLocalAssets(PlaybackBackend backend, PlaybackVariant variant) {
    final references = {
      for (final format in [variant.format, variant.audio])
        if (format?.appOwnedFile != null)
          if (format?.raw['local_reference'] case final String reference) reference,
    };
    if (references.isNotEmpty) _backendLocalAssets[backend] = references;
  }

  Future<void> _disposeBackend(PlaybackBackend? backend) async {
    if (backend == null) return;
    try {
      await backend.dispose();
    } finally {
      _backendLocalAssets.remove(backend);
    }
  }

  BackgroundPlayback? _background;
  PlaybackStartupProtection? _startupProtection;
  PlaybackStartupWindow? _startupWindow;
  int? _startupOpeningGeneration;
  int? _keptCompletionGeneration;

  PlaybackStartupWindow? _beginPlaybackStartup() {
    final protection = _startupProtection;
    if (protection == null) return null;
    return _startupWindow ??= protection.begin(_expirePlaybackStartup);
  }

  void _endPlaybackStartup() {
    final window = _startupWindow;
    _startupWindow = null;
    _startupOpeningGeneration = null;
    window?.end();
  }

  void _endAbandonedStartup() {
    _endPlaybackStartup();
    final generation = _generation;
    if (_keptCompletionGeneration != generation ||
        state.phase != PlaybackPhase.completed) {
      return;
    }
    _keptCompletionGeneration = null;
    _background?.publish(state);
    unawaited(_enqueue(() async {
      if (_current(generation) && _startupWindow == null) {
        await _background?.deactivate();
      }
    }));
  }

  void _expirePlaybackStartup() {
    if (_disposed || _startupWindow == null) return;
    final wasOpening = _startupOpeningGeneration == _generation;
    final request = state.request;
    _endAbandonedStartup();
    _pauseRequested = true;
    _resetQueueRecovery();
    _detachDiscovery();
    // Do not let old resolve/open results autoplay when the device wakes.
    // If the old track is still audible, leave it alone.
    if (wasOpening && request != null && !state.snapshot.playing &&
        state.phase != PlaybackPhase.completed) {
      _fail(_generation, request, 'timeout');
    }
  }
  ListeningRecorder? _listening;
  List<PlaybackVariant> _variants = const [];
  ExtractedMedia? _recentMedia;
  (String, String)? _recentSource;
  Timer? _expiry;
  Completer<void>? _sourceCancel;
  int _sourceEpoch = 0;
  bool _recoveryUsed = false;
  bool _recoveryMayFallback = false;
  bool _pauseRequested = false;

  void _cancelSourceSwitch() {
    _sourceEpoch++;
    final cancel = _sourceCancel;
    if (cancel != null && !cancel.isCompleted) {
      cancel.complete();
    }
    _sourceCancel = null;
  }

  void cancelSourceSwitch() {
    _cancelSourceSwitch();
    if (state.switchingSource || state.recovering) {
      state = state.copyWith(clearSourceTransition: true, recovering: false);
    }
  }

  void setSourceMode(SourceSelectionMode mode) {
    if (state.sourceMode == mode) return;
    cancelSourceSwitch();
    state = state.copyWith(sourceMode: mode);
  }

  MusicItem _withLocalAttachment(MusicItem item) {
    if (attachmentAnchors(item).isEmpty) return item;
    final attachments = ref.read(localTrackAttachmentsProvider).asData?.value;
    return attachments == null ? item : withAttachedAudio(item, attachments);
  }

  MusicItem _switchItem(PlaybackRequest request) {
    final discovery = ref.read(playbackDiscoveryProvider);
    return _withLocalAttachment(
      discovery.matches(request) ? discovery.item! : request.item,
    );
  }

  Future<ExtractedMedia> _resolveRequest(PlaybackRequest request, {bool requireSelected = false}) async {
    final resolve = ref.read(playbackResolverProvider);
    if (request.source.provider != localTrackProvider) {
      return resolve(request.source);
    }
    final attachments = ref.read(localTrackAttachmentsProvider).asData?.value;
    final refs = attachments == null ? const <String>[] :
        localQualityReferences(request.item, attachments);
    final formats = <MediaFormat>[];
    final ordered = {request.source.url, ...refs};
    for (final reference in ordered) {
      try {
        final media = await resolve(PlaybackSource(localTrackProvider, reference));
        formats.addAll(media.formats.where((f) => f.appOwnedFile != null));
      } catch (_) {
        if (requireSelected && reference == request.source.url) rethrow;
        // A missing variant must not make the other local copies unplayable.
      }
    }
    if (formats.isEmpty) throw const ExtractionException('local_file_missing');
    return ExtractedMedia.localFormats(formats);
  }

  bool _hasLocalQuality(MusicItem item, PlaybackSource source) {
    if (source.provider != localTrackProvider) return false;
    final map = ref.read(localTrackAttachmentsProvider).asData?.value;
    return map != null && localQualityReferences(item, map).contains(source.url);
  }

  bool _sameSource(PlaybackSource a, PlaybackSource b) =>
      a.provider == b.provider && a.url == b.url;

  Future<void> switchSource(String provider, String url, {bool restart = false}) async {
    final view = state;
    final request = view.request;
    if (request == null || request.possible || view.switchingQuality ||
        (view.phase != PlaybackPhase.active && view.phase != PlaybackPhase.failed)) {
      return;
    }
    final item = _switchItem(request);
    final choices = verifiedPlaybackSources(item, ref.read(providerPolicyControllerProvider));
    final requested = PlaybackSource(provider, url);
    final source = choices.where((s) => _sameSource(s, requested)).firstOrNull ??
        (_hasLocalQuality(item, requested) ? requested : null);
    if (source == null) return;
    if (_sameSource(source, request.source)) {
      if (view.switchingSource || view.recovering) cancelSourceSwitch();
      return;
    }
    if (view.phase == PlaybackPhase.failed) {
      if (ref.read(playbackDiscoveryProvider).finding) _detachDiscovery();
      final start = _start(PlaybackRequest(item, source), sourceMode: SourceSelectionMode.manual);
      if (_discoveryEntry == null) {
        unawaited(_discover(item, finding: false, retry: false));
      }
      await start;
      return;
    }
    if (_backend == null) return;
    if (restart) {
      if (view.rejectedSource == null ||
          !_sameSource(view.rejectedSource!, source)) {
        return;
      }
      // A failed staged online open may require releasing the local native
      // backend first. Only do that when the user expressly chooses to restart.
      if (view.sourceIssue == SourceSwitchIssue.unavailable &&
          request.source.provider == localTrackProvider &&
          source.provider != localTrackProvider) {
        _detachDiscovery();
        final start = _start(PlaybackRequest(item, source), sourceMode: SourceSelectionMode.manual);
        unawaited(_discover(item, finding: false, retry: false));
        await start;
        return;
      }
      if (view.sourceIssue != SourceSwitchIssue.timelineMismatch) return;
    }
    if (ref.read(playbackDiscoveryProvider).finding) {
      _detachDiscovery();
    }
    _pauseRequested = false;
    final beforeSwitch = _sourceEpoch;
    final generation = _generation;
    final committed = await _stageSource(request, item, source,
        restart: restart, recovery: false);
    final issue = state.sourceIssue;
    final code = state.sourceFailureCode;
    // An explicit local-to-online selection may encounter a transient
    // upstream or staged-player startup failure. Try one fresh preparation,
    // retaining the old local session. Never retry a timeline mismatch,
    // access restriction, changed selection or cancelled request.
    if (!committed && !restart &&
        request.source.provider == localTrackProvider &&
        source.provider != localTrackProvider &&
        _current(generation) && _sourceEpoch == beforeSwitch + 1 &&
        identical(state.request, request) && !_pauseRequested &&
        state.phase == PlaybackPhase.active &&
        issue == SourceSwitchIssue.unavailable &&
        state.rejectedSource != null &&
        _sameSource(state.rejectedSource!, source) &&
        _enabled(request) && _enabled(PlaybackRequest(item, source)) &&
        (code == null || const {'network_error', 'network_timeout', 'timeout', 'service_unavailable'}.contains(code))) {
      switchTrace('stage_retry', () => 'reason=${code ?? 'prepare_failed'}');
      await _stageSource(request, _switchItem(request), source,
          restart: false, recovery: false);
    }
  }

  Future<bool> _stageSource(PlaybackRequest original, MusicItem item, PlaybackSource source,
      {required bool restart, required bool recovery}) async {
    _cancelSourceSwitch();
    final epoch = _sourceEpoch;
    final generation = _generation;
    final cancel = _sourceCancel = Completer<void>();
    final policy = ref.read(providerPolicyControllerProvider);
    final previous = _backend;
    if (previous == null) {
      _cancelSourceSwitch();
      return false;
    }
    final nextRequest = PlaybackRequest(item, source);
    final oldMode = state.quality?.mode ?? PlaybackMode.audio;
    if (recovery) {
      _recoveryMayFallback = false;
    }
    state = state.copyWith(clearSourceTransition: true, recovering: recovery);
    state = state.copyWith(pendingSource: source,
        sourceMode: recovery ? state.sourceMode : SourceSelectionMode.manual);
    var committed = false;
    var step = 'validate';
    final traceClock = Stopwatch()..start();
    switchTrace('stage_start', () => 'from_local=${original.source.provider == localTrackProvider} to_local=${source.provider == localTrackProvider} provider=${playbackProviderLabel(source.provider)} restart=$restart');

    await _enqueue(() async {
      bool owned() => _current(generation) && epoch == _sourceEpoch &&
          !cancel.isCompleted && identical(previous, _backend) &&
          identical(state.request, original);
      bool current() => owned() && state.phase == PlaybackPhase.active &&
          identical(policy, ref.read(providerPolicyControllerProvider)) &&
          _enabled(original) && _enabled(nextRequest);
      bool sameRecording() => _sameSource(original.source, source) ||
          verifiedPlaybackSources(_switchItem(original), policy).any((s) => _sameSource(s, source)) ||
          _hasLocalQuality(_switchItem(original), source);
      PlaybackBackend? staged;
      StreamSubscription<PlaybackFailure>? errors;
      var rejected = Completer<void>();
      Future<void> interrupted = Future.any([cancel.future, rejected.future]);
      final wasPlaying = previous.snapshot.playing || (recovery && state.snapshot.playing);
      PlaybackFailure? failureKind;
      var paused = false;
      var issue = SourceSwitchIssue.unavailable;
      String? failureCode;
      try {
        if (!current() || !sameRecording()) return;
        // Fresh resolve only for the selected candidate; never test all options.
        step = 'resolve';
        final media = await _resolveRequest(nextRequest, requireSelected: true);
        switchTrace('stage_resolved', () => 'formats=${media.formats.length} ms=${traceClock.elapsedMilliseconds}');
        if (!current() || !sameRecording()) return;
        var variants = _eligibleVariants(media, nextRequest, DateTime.now().toUtc());
        final initial = source.provider == localTrackProvider
            ? variants.firstOrNull
            : variants.where((v) => v.quality.mode == oldMode).firstOrNull ??
                (!recovery && original.source.provider == localTrackProvider
                    ? variants.firstOrNull : null);
        if (initial == null) {
          failureCode = 'no_formats';
          return;
        }
        var selected = initial;
        // One fresh extraction on an initial signed-media URL rejection.
        // This is not an extraction-level access denial; never repeat the
        // rejected URL, add credentials, or request a different recording.
        var refreshedAfterForbidden = false;
        while (true) {
          if (!current() || !sameRecording()) return;
          step = 'backend_create';
          switchTrace('stage_format', () => 'mode=${selected.quality.mode.name} hls=${selected.format.isHls} app_file=${selected.format.appOwnedFile != null}');
          final attempt = staged = ref.read(playbackBackendFactoryProvider)();
          final signal = rejected = Completer<void>();
          interrupted = Future.any([cancel.future, signal.future]);
          errors = attempt.errors.listen((failure) {
            failureKind = failure;
            if (failure == PlaybackFailure.initialFormatForbidden || failure == PlaybackFailure.accessDenied) {
              failureCode = 'access_denied';
            } else if (failure == PlaybackFailure.transientUpstream) {
              failureCode = 'service_unavailable';
            }
            switchTrace('candidate_error', () => 'kind=${failure.name} step=$step ms=${traceClock.elapsedMilliseconds}');
            if (!signal.isCompleted) signal.complete();
          });
          // Native open stays serialized until it settles. At most one staged
          // backend exists, and the audible previous session stays untouched.
          var ready = false;
          try {
            step = 'candidate_open';
            _reserveLocalAssets(attempt, selected);
            if (selected.quality.mode == PlaybackMode.video) {
              if (attempt is! VideoPlaybackBackend) return;
              await attempt.openVideo(selected.format, audio: selected.audio, volume: 0);
            } else {
              await attempt.open(selected.format, volume: 0);
            }
            step = 'candidate_ready';
            ready = current() && !signal.isCompleted &&
                await _awaitSnapshot(attempt, (s) => s.ready, interrupted);
          } catch (_) {
            if (failureKind != PlaybackFailure.initialFormatForbidden) rethrow;
          }
          if (ready && current() && !signal.isCompleted) break;
          if (!current() || !sameRecording() || recovery ||
              original.source.provider != localTrackProvider ||
              !_isYouTube(nextRequest) || selected.quality.mode != PlaybackMode.audio ||
              selected.format.isHls ||
              failureKind != PlaybackFailure.initialFormatForbidden ||
              refreshedAfterForbidden) { return; }
          refreshedAfterForbidden = true;
          final refused = selected.format.url;
          await errors.cancel();
          errors = null;
          await _disposeBackend(attempt);
          staged = null;
          if (!current() || !sameRecording()) return;
          step = 'fresh_resolve';
          switchTrace('stage_reextract', () => 'reason=initial_media_403');
          final fresh = await _resolveRequest(nextRequest, requireSelected: true);
          if (!current() || !sameRecording()) return;
          final now = DateTime.now().toUtc();
          variants = _eligibleVariants(fresh, nextRequest, now);
          final eligible = variants.where((v) =>
              v.quality.mode == PlaybackMode.audio && v.format.url != refused &&
              !v.needsRefresh(now)).toList();
          final replacement = eligible.where((v) => !v.format.isHls &&
              v.format.id == selected.format.id).firstOrNull ??
              eligible.where((v) => v.format.isHls).firstOrNull ??
              eligible.firstOrNull;
          if (replacement == null) return;
          switchTrace('stage_fresh_format', () => 'link_changed=true hls=${replacement.format.isHls}');
          failureKind = null;
          failureCode = null;
          selected = replacement;
        }
        final candidate = staged;
        switchTrace('candidate_ready', () => 'duration_ms=${candidate.snapshot.duration.inMilliseconds} previous_duration_ms=${previous.snapshot.duration.inMilliseconds}');
        step = 'candidate_pause';
        await candidate.pause();
        if (!current() || rejected.isCompleted ||
            !await _awaitSnapshot(candidate, (s) => !s.playing, interrupted)) {
          return;
        }
        step = 'timeline';
        final oldSnapshot = previous.snapshot;
        if (!restart && !compatiblePlaybackTimeline(oldSnapshot, candidate.snapshot)) {
          issue = SourceSwitchIssue.timelineMismatch;
          return;
        }
        step = 'previous_pause';
        if (previous.snapshot.playing) {
          paused = true;
          await previous.pause();
          if (!await _awaitSnapshot(previous, (s) => !s.playing, interrupted)) {
            return;
          }
        }
        if (!current() || rejected.isCompleted) return;
        step = 'candidate_seek';
        final target = restart ? Duration.zero : previous.snapshot.position;
        if (target > Duration.zero) {
          if (candidate.snapshot.duration < target) {
            issue = SourceSwitchIssue.timelineMismatch;
            return;
          }
          issue = SourceSwitchIssue.timelineMismatch;
          await candidate.seek(target);
          if (!await _awaitSnapshot(candidate,
              (s) => (s.position - target).inMilliseconds.abs() <= 250, interrupted)) {
            return;
          }
          issue = SourceSwitchIssue.unavailable;
        } else if (candidate.snapshot.position > const Duration(milliseconds: 250)) {
          await candidate.seek(Duration.zero);
          if (!await _awaitSnapshot(candidate, (s) => s.position <= const Duration(milliseconds: 250), interrupted)) {
            issue = SourceSwitchIssue.timelineMismatch;
            return;
          }
        }
        if (!current() || rejected.isCompleted || !sameRecording() ||
            selected.needsRefresh(DateTime.now().toUtc())) {
          return;
        }
        step = 'audio_focus';
        final resume = wasPlaying && !_pauseRequested;
        if (resume && await _background?.activate() == false) return;
        if (!current() || rejected.isCompleted) return;
        await _syncVideoRendering(candidate, selected.quality.mode);
        if (!current() || rejected.isCompleted) return;
        step = 'resume';
        await candidate.setVolume(state.volume);
        if (!current() || rejected.isCompleted) return;
        if (resume) {
          await candidate.play();
        }
        if (!current() ||
            rejected.isCompleted ||
            !sameRecording() ||
            (_pauseRequested && resume)) {
          return;
        }
        final oldUpdates = _updates;
        final oldErrors = _errors;
        _backend = candidate;
        staged = null;
        _variants = variants;
        _forgetResolution();
        _observeBackend(candidate, generation, nextRequest);
        final mode = state.sourceMode;
        state = PlaybackView(phase: PlaybackPhase.active, request: nextRequest,
            snapshot: candidate.snapshot, volume: state.volume,
            quality: selected.quality, qualities: _qualityChoices(variants), sourceMode: mode);
        committed = true;
        step = 'committed';
        try {
          await oldUpdates?.cancel();
          await oldErrors?.cancel();
        } finally {
          await _disposeBackend(previous);
        }
        debugDiagnostic('playback.source_switch', () => 'committed provider=${playbackProviderLabel(source.provider)}');
      } catch (error, stack) {
        if (error is ExtractionException) failureCode = error.code;
        switchTrace('stage_exception', () => 'step=$step type=${error.runtimeType}');
        if (recovery && current() && error is ExtractionException &&
            const {'network_timeout', 'timeout', 'network_error', 'service_unavailable'}.contains(error.code)) {
          _recoveryMayFallback = true;
        }
        debugDiagnosticError('playback.source_switch', error, stack, category: 'player_error');
      } finally {
        switchTrace('stage_end', () => 'step=$step committed=$committed issue=${issue.name} failure=${failureKind?.name ?? 'none'} ms=${traceClock.elapsedMilliseconds} cancelled=${cancel.isCompleted}');
        try {
          await errors?.cancel();
          await _disposeBackend(staged);
        } finally {
          // Roll back a paused old backend only if still the same session and
          // the user did not request pause/stop. Latest switch may be queued.
          if (!committed && _current(generation) && identical(previous, _backend)) {
            if (recovery && current() && failureKind == PlaybackFailure.transientUpstream) {
              _recoveryMayFallback = true;
            }
            if (paused && wasPlaying && state.phase == PlaybackPhase.active &&
                !previous.snapshot.playing && !_pauseRequested && _enabled(original)) {
              try { await previous.play(); } catch (_) { _fail(generation, original, 'playback_failed'); }
            }
            if (owned()) {
              state = state.copyWith(clearSourceTransition: true, recovering: false);
              if (state.phase == PlaybackPhase.active) {
                state = state.copyWith(rejectedSource: source, sourceIssue: issue,
                      sourceFailureCode: failureCode);
              }
            }
          }
          if (identical(_sourceCancel, cancel)) _sourceCancel = null;
        }
      }
    });
    return committed;
  }

  void _recoverTransient(int generation, PlaybackRequest request) {
    if (!_current(generation) || _recoveryUsed || state.switchingSource || state.switchingQuality ||
        state.phase != PlaybackPhase.active || !state.snapshot.playing || request.possible) {
      _fail(generation, request, 'playback_failed');
      return;
    }
    _recoveryUsed = true;
    final item = _switchItem(request);
    final mode = state.sourceMode;
    final policy = ref.read(providerPolicyControllerProvider);
    final choices = verifiedPlaybackSources(item, policy);
    _pauseRequested = false;
    unawaited(() async {
      final first = _stageSource(request, item, request.source, restart: false, recovery: true);
      var epoch = _sourceEpoch;
      final restored = await first;
      if (restored || epoch != _sourceEpoch || !_current(generation) ||
          state.phase != PlaybackPhase.active || _pauseRequested || state.switchingSource ||
          !identical(policy, ref.read(providerPolicyControllerProvider)) || !identical(state.request, request)) {
        return;
      }
      if (_recoveryMayFallback && mode == SourceSelectionMode.automatic && state.sourceMode == mode) {
        final alternate = choices.where((s) => !_sameSource(s, request.source)).firstOrNull;
        if (alternate != null) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          if (epoch != _sourceEpoch || !_current(generation) ||
              state.phase != PlaybackPhase.active || _pauseRequested || state.switchingSource ||
              !identical(policy, ref.read(providerPolicyControllerProvider)) || !identical(state.request, request)) {
            return;
          }
          final next = _stageSource(request, item, alternate, restart: false, recovery: true);
          epoch = _sourceEpoch;
          if (await next) return;
        }
      }
      if (epoch == _sourceEpoch &&
          _current(generation) &&
          identical(state.request, request) &&
          state.phase == PlaybackPhase.active &&
          !state.switchingSource &&
          !_pauseRequested) {
        if (_backend?.snapshot.ready == true &&
            _backend?.snapshot.playing == true) {
          return;
        }
        _fail(generation, request, 'playback_failed');
      }
    }());
  }
  int _discoveryEpoch = 0;
  DetailEntry? _discoveryEntry;
  VoidCallback? _discoveryListener;
  Future<void>? _discoveryWork;
  bool _ownsDiscovery = false;
  MusicItem? _discoverySeed;

  void _detachDiscovery({bool publish = true}) {
    _discoveryEpoch++;
    final entry = _discoveryEntry;
    final listener = _discoveryListener;
    final work = _discoveryWork;
    if (entry != null && listener != null) {
      entry.removePlaybackListener(listener);
    }
    if (entry != null && work != null && _ownsDiscovery) {
      entry.cancelPlaybackDiscovery(work);
    }
    _discoveryEntry = null;
    _discoveryListener = null;
    _discoveryWork = null;
    _ownsDiscovery = false;
    _discoverySeed = null;
    if (publish && !_disposed) {
      ref.read(playbackDiscoveryProvider.notifier).publish(const PlaybackDiscoveryView());
    }
  }

  void cancelSourceDiscovery() {
    _detachDiscovery();
    if (_startupOpeningGeneration == null) _endAbandonedStartup();
  }

  Future<void> retrySourceDiscovery() async {
    final seed = _discoverySeed;
    if (seed != null && ref.read(playbackDiscoveryProvider).exhausted) {
      await _playTrack(seed, retryDiscovery: true);
    }
  }

  void refreshAttachedSources(MusicItem item) {
    final request = state.request;
    final policy = ref.read(providerPolicyControllerProvider);
    final view = ref.read(playbackDiscoveryProvider);
    if (request == null || request.possible ||
        !item.links.containsKey(localTrackProvider) ||
        !samePlaybackRecording(item, request.item, policy) ||
        view.running || _discoveryWork != null ||
        !canResolvePlaybackMetadata(_switchItem(request), policy)) {
      return;
    }
    final seed = _switchItem(request);
    _detachDiscovery(publish: false);
    unawaited(_discover(seed, finding: false, retry: true));
  }

  Future<void> _discover(MusicItem selected, {required bool finding, required bool retry}) async {
    final seed = withoutAttachedAudio(selected);
    if (seed.links.containsKey(localTrackProvider)) return;
    final hybrid = !identical(seed, selected);
    final factory = ref.read(playbackDiscoveryEntryProvider);
    if (factory == null) return;
    final epoch = _discoveryEpoch;
    final policy = ref.read(providerPolicyControllerProvider);
    if (seed.source['candidate'] == true ||
        !seed.links.keys.any(policy.enabled.contains)) {
      return;
    }
    bool current() => !_disposed && epoch == _discoveryEpoch &&
        identical(policy, ref.read(providerPolicyControllerProvider));
    _discoverySeed = seed;
    DetailEntry? candidateEntry;
    try {
      candidateEntry = factory(seed);
    } catch (_) {
      // Optional metadata lookup must not interrupt foreground playback.
    }
    final entry = candidateEntry;
    if (entry == null) {
      if (finding && current()) {
        ref.read(playbackDiscoveryProvider.notifier).publish(
            PlaybackDiscoveryView(item: seed, exhausted: true));
      }
      return;
    }
    _discoveryEntry = entry;
    final generation = entry.discovery.policyGeneration;
    bool valid() => current() && generation == entry.discovery.policyGeneration;
    var running = finding || canResolvePlaybackMetadata(seed, policy);
    var started = !finding;
    Future<void>? firstStart;
    // Require the original exact enabled anchor to survive projection. Never
    // select an unrelated alternate or a possible candidate by name.
    MusicItem projected() {
      final candidate = entry.visibleItem;
      if (candidate != null && candidate.source['candidate'] != true &&
          !(candidate.matchStatus?.startsWith('possible') ?? false) &&
          seed.links.entries.any((link) => policy.enabled.contains(link.key) &&
              candidate.links[link.key] == link.value)) {
        if (hybrid) return mergeAttachedTrackDiscovery(selected, candidate);
        // Keep already observed artwork for exact pages when discovery returns
        // a sparse representation. Discovery still owns identity and links.
        final artwork = Map<String, dynamic>.from(candidate.source['artwork'] as Map? ?? {});
        final previous = seed.source['artwork'] as Map? ?? {};
        for (final provider in candidate.links.keys) {
          if (candidate.links[provider] != seed.links[provider]) continue;
          final images = mergeArtwork([
            ...artworkList(artwork[provider]),
            ...artworkList(previous[provider]),
          ]);
          if (images.isNotEmpty) artwork[provider] = images;
        }
        return MusicItem(kind: candidate.kind, name: candidate.name,
            artists: candidate.artists, links: candidate.links,
            matchStatus: candidate.matchStatus,
            source: {...candidate.source, if (artwork.isNotEmpty) 'artwork': artwork});
      }
      return selected;
    }
    void publish() {
      if (!valid()) return;
      final item = projected();
      if (!started && running) {
        final source = selectPlaybackSource(item, policy);
        if (source != null) {
          started = true;
          firstStart = _start(PlaybackRequest(item, source));
        }
      }
      ref.read(playbackDiscoveryProvider.notifier).publish(PlaybackDiscoveryView(
        item: item, running: running || entry.loading, finding: running && !started,
        exhausted: !running && !started,
        possibleSources: List.unmodifiable(entry.possibleSources.where((source) =>
            canPlaySource(source.provider, source.url, policy.enabled))),
      ));
    }
    _discoveryListener = publish;
    entry.addPlaybackListener(publish);
    publish();
    if (!running) return;
    try {
      // Do not dispatch work queued behind maintenance after this intent was
      // cancelled or its provider policy changed.
      final maintenance = entry.discovery.maintenance;
      if (maintenance != null) {
        await maintenance;
      }
      if (!valid()) return;
      _ownsDiscovery = !entry.hasPendingLoad;
      final work = entry.discoverForPlayback(retry: retry);
      _discoveryWork = work;
      await work;
    } catch (_) {
      // Resolution failures are surfaced as exhausted, never raw payloads.
    } finally {
      if (valid()) {
        // The final publication may contain the first exact source even
        // if no intermediate notification was sent.
        publish();
        running = false;
        publish();
        _ownsDiscovery = false;
        _discoveryWork = null;
      }
    }
    final start = firstStart;
    if (start != null) {
      await start;
    }
  }

  void _forgetResolution() {
    _expiry?.cancel();
    _recentMedia = null;
    _recentSource = null;
  }

  Completer<void>? _qualityCancel;
  StreamSubscription<PlaybackSnapshot>? _updates;
  StreamSubscription<PlaybackFailure>? _errors;

  bool _autoplayScheduled = false;
  bool _autoplayBusy = false;
  int _autoplayCancellation = 0;
  (int, int, ProviderSelection)? _autoplayAttempt;
  MusicItem? _autoplaySeed;

  void _cancelAutoplayWork() {
    _autoplayCancellation++;
    _autoplayAttempt = null;
    _autoplaySeed = null;
  }

  void _scheduleAutoplay() {
    if (_disposed || _autoplayScheduled) return;
    final queue = ref.read(musicQueueProvider);
    if (!queue.mayRecommend || _autoplayBusy) return;
    _autoplayScheduled = true;
    scheduleMicrotask(() {
      _autoplayScheduled = false;
      if (!_disposed) unawaited(_fillAutoplay());
    });
  }

  Future<void> _fillAutoplay() async {
    if (_disposed || _autoplayBusy || _pauseRequested) return;
    final queue = ref.read(musicQueueProvider);
    final view = state;
    final request = view.request;
    if (!queue.mayRecommend ||
        request == null ||
        view.phase != PlaybackPhase.active ||
        !view.snapshot.ready ||
        !view.snapshot.playing ||
        view.snapshot.buffering ||
        view.switchingSource ||
        view.switchingQuality ||
        view.recovering ||
        !_queueMatches(request)) {
      return;
    }
    if (queue.upcoming.where((e) => _automaticQueueEligible(e.item)).length >=
        2) {
      _autoplayAttempt = null;
      return;
    }
    final current = queue.current!;
    final policy = ref.read(providerPolicyControllerProvider);
    final key = (queue.autoplayEpoch, current.id, policy);
    final seed = request.item;
    if (_autoplayAttempt == key &&
        _autoplaySeed != null &&
        sharesPlaybackIdentity(_autoplaySeed!, seed)) {
      return;
    }
    _autoplayAttempt = key;
    _autoplaySeed = seed;
    _autoplayBusy = true;
    final queueController = ref.read(musicQueueProvider.notifier);
    queueController.setRecommendationStatus(
      QueueRecommendationStatus.loading,
      epoch: key.$1,
      currentId: key.$2,
    );
    final cancellation = _autoplayCancellation;
    bool cancelled() {
      if (_disposed ||
          _pauseRequested ||
          cancellation != _autoplayCancellation) {
        return true;
      }
      final now = ref.read(musicQueueProvider);
      final currentRequest = state.request;
      return !now.mayRecommend ||
          now.autoplayEpoch != key.$1 ||
          now.current?.id != key.$2 ||
          !identical(policy, ref.read(providerPolicyControllerProvider)) ||
          currentRequest == null ||
          !sharesPlaybackIdentity(seed, currentRequest.item);
    }

    final watch = Stopwatch()..start();
    recommendationTrace(
      'autoplay.request',
      () =>
          'local_source=${request.source.provider == localTrackProvider} '
          'possible=${request.possible} links=${seed.links.length} '
          'anchors=${attachmentAnchors(seed).length} '
          'queue_anchors=${attachmentAnchors(current.item).length} '
          'duration_known=${view.snapshot.duration.inMilliseconds > 0} '
          'excluded=${1 + queue.previous.length + queue.upcoming.length + queue.dismissed.length}',
    );
    try {
      final candidates = await ref.read(relatedTracksLoaderProvider)(
        seed,
        view.snapshot.duration.inMilliseconds,
        policy,
        [
          current.item,
          ...queue.previous.map((e) => e.item),
          ...queue.upcoming.map((e) => e.item),
          ...queue.dismissed,
        ],
        cancelled,
      );
      recommendationTrace(
        'autoplay.loaded',
        () =>
            'rows=${candidates.length} cancelled=${cancelled()} '
            'active=${state.phase == PlaybackPhase.active} playing=${state.snapshot.playing} '
            'elapsed_ms=${watch.elapsedMilliseconds}',
      );
      if (cancelled() ||
          state.phase != PlaybackPhase.active ||
          !state.snapshot.playing) {
        return;
      }
      final latest = ref.read(musicQueueProvider);
      if (latest.upcoming.where((e) => _automaticQueueEligible(e.item)).length <
          2) {
        queueController.appendRecommended(
          candidates.where(_automaticQueueEligible),
          epoch: key.$1,
          currentId: key.$2,
        );
      }
      final count = ref
          .read(musicQueueProvider)
          .upcoming
          .where((e) => e.recommended)
          .length;
      recommendationTrace(
        'autoplay.admission',
        () =>
            'eligible=${candidates.where(_automaticQueueEligible).length} recommended=$count',
      );
      queueController.setRecommendationStatus(
        candidates is RelatedTracksResult &&
                candidates.status == RelatedRecordingStatus.unavailable &&
                count < 2
            ? QueueRecommendationStatus.unavailable
            : count == 0
            ? QueueRecommendationStatus.empty
            : count < 5
            ? QueueRecommendationStatus.limited
            : QueueRecommendationStatus.ready,
        epoch: key.$1,
        currentId: key.$2,
      );
    } catch (error) {
      recommendationTrace(
        'autoplay.error',
        () =>
            'type=${error.runtimeType} elapsed_ms=${watch.elapsedMilliseconds}',
      );
      if (!cancelled()) {
        queueController.setRecommendationStatus(
          QueueRecommendationStatus.unavailable,
          epoch: key.$1,
          currentId: key.$2,
        );
      }
    } finally {
      if (!_disposed && cancelled()) {
        queueController.setRecommendationStatus(
          QueueRecommendationStatus.idle,
          epoch: key.$1,
          currentId: key.$2,
        );
      }
      _autoplayBusy = false;
      if (!_disposed) _scheduleAutoplay();
    }
  }

  @override
  PlaybackView build() {
    ref.read(possibleQueueFallbackProvider);
    _listening = ref.read(listeningRecorderProvider);
    _startupProtection = ref.read(playbackStartupProtectionProvider);
    final background = _background = ref.read(backgroundPlaybackProvider);
    listenSelf((_, _) => _scheduleAutoplay());
    ref.listen(musicQueueProvider, (_, _) => _scheduleAutoplay());
    if (background != null) {
      background.bind(play: play, pause: pause, stop: stop, seek: seek);
      listenSelf((_, next) {
        if (next.phase == PlaybackPhase.completed &&
            _keptCompletionGeneration == _generation) {
          return;
        }
        background.publish(next);
        final request = next.request;
        final discovery = ref.read(playbackDiscoveryProvider);
        if (request != null && discovery.matches(request)) {
          background.updateDiscoveredArtwork(request, discovery.item!);
        }
      });
      ref.listen(playbackDiscoveryProvider, (_, next) {
        final request = state.request;
        if (request != null && next.matches(request)) {
          background.updateDiscoveredArtwork(request, next.item!);
        }
      });
    }
    ref.listen(providerPolicyControllerProvider, (_, next) {
      _cancelAutoplayWork();
      _forgetResolution();
      cancelSourceSwitch();
      _detachDiscovery();
      if (_startupOpeningGeneration == null) _endAbandonedStartup();
      final request = state.request;
      if (request != null && !canPlaySource(request.source.provider, request.source.url, next.enabled)) {
        unawaited(stop(clearQueue: false));
      } else {
        if (request != null && !request.possible) {
          unawaited(_discover(request.item, finding: false, retry: false));
        }
        background?.refreshArtwork();
      }
    });
    ref.onDispose(() {
      _listening?.end();
      _forgetResolution();
      _disposed = true;
      _endPlaybackStartup();
      _cancelSourceSwitch();
      _detachDiscovery(publish: false);
      background?.unbind();
      _generation++;
      _cancelQualitySwitch();
      unawaited(_enqueue(_release));
    });
    return const PlaybackView();
  }

  bool _current(int generation) => !_disposed && _generation == generation;

  Future<void> _enqueue(Future<void> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.catchError((Object error, StackTrace stack) {
      debugDiagnosticError(
        'playback.queue',
        error,
        stack,
        category: 'queue_error',
      );
    });
    return _tail;
  }

  Future<void> _release({bool deactivate = true}) async {
    await _updates?.cancel();
    await _errors?.cancel();
    _updates = null;
    _errors = null;
    final backend = _backend;
    _backend = null;
    try {
      await _disposeBackend(backend);
    } finally {
      if (deactivate) await _background?.deactivate();
    }
  }

  /// Explicit source picker action. The selected link must belong to this
  /// exact recording and pass the current provider policy again.
  Future<void> playVerifiedSource(MusicItem item, String provider, String url) async {
    final policy = ref.read(providerPolicyControllerProvider);
    final request = state.request;
    // A currently explicit candidate must not be silently relabeled as an
    // exact recording by reopening its source picker.
    if (request != null && request.possible && request.source.provider == provider &&
        request.source.url == url) {
      return;
    }
    final activeItem = request == null || request.possible ? null : _switchItem(request);
    final selectedItem = activeItem != null && samePlaybackRecording(item, activeItem, policy)
        ? activeItem : _withLocalAttachment(item);
    final active = identical(activeItem, selectedItem);
    final source = verifiedPlaybackSources(selectedItem, policy)
        .where((s) => s.provider == provider && s.url == url).firstOrNull;
    if (source == null) return;
    if (active && request != null && state.loading) return;
    if (active && request != null && (state.phase == PlaybackPhase.active || state.phase == PlaybackPhase.failed)) {
      if (_sameSource(request.source, source)) {
        if (state.phase == PlaybackPhase.failed) await retry();
        return;
      }
      await switchSource(provider, url);
      return;
    }
    ref.read(musicQueueProvider.notifier).start([selectedItem], 0);
    _detachDiscovery();
    final start = _start(PlaybackRequest(selectedItem, source),
        sourceMode: SourceSelectionMode.manual);
    unawaited(_discover(selectedItem, finding: false, retry: false));
    await start;
  }

  bool _queueEligible(MusicItem seed) {
    final item = _withLocalAttachment(seed);
    final policy = ref.read(providerPolicyControllerProvider);
    return selectPlaybackSource(item, policy) != null ||
        (canDiscoverPlayback(item, policy) && ref.read(playbackDiscoveryEntryProvider) != null);
  }

  bool _automaticQueueEligible(MusicItem item) =>
      item.source['candidate'] != true &&
      !(item.matchStatus?.startsWith('possible') ?? false) &&
      _queueEligible(item);

  Future<void> playTrack(MusicItem item) => playCollection([item], 0);

  Future<void> playRelatedTrack(MusicItem item) =>
      playCollection([item], 0, radio: true);

  /// Explicit Radio entry point for a selected recording. Preserve existing
  /// manual additions, replace automatic context through the normal play path.
  Future<void> startTrackRadio(MusicItem item) async {
    if (_disposed || !_automaticQueueEligible(item)) return;
    final queue = ref.read(musicQueueProvider.notifier);
    queue.setRepeat(QueueRepeat.off);
    if (state.phase == PlaybackPhase.active &&
        matchesPlaybackRow(item, state.request)) {
      if (_queueMatches(state.request)) {
        queue.startCurrentRadio();
      } else {
        queue.start([item], 0, radio: true);
      }
      return; // Never restart the recording already playing.
    }
    await playRelatedTrack(item);
  }

  Future<void> playAll(
    List<MusicItem> items, {
    String? context,
    bool shuffle = false,
    int? playlistId,
    List<int>? slotIds,
  }) async {
    final order = List<int>.generate(items.length, (index) => index);
    if (shuffle) order.shuffle();
    final first = order.where((i) => _automaticQueueEligible(items[i])).firstOrNull;
    if (first == null) return;
    await playCollection(items, first, context: context, shuffle: shuffle,
      playlistId: playlistId, slotIds: slotIds);
  }

  Future<void> playCollection(List<MusicItem> items, int index, {
    String? context, bool shuffle = false, int? playlistId, List<int>? slotIds,
    bool radio = false,
  }) async {
    if (index < 0 || index >= items.length || !_queueEligible(items[index])) {
      return;
    }
    _resetQueueRecovery();
    ref.read(musicQueueProvider.notifier).start(items, index, context: context, shuffle: shuffle,
      playlistId: playlistId, slotIds: slotIds, radio: radio);
    final queue = ref.read(musicQueueProvider);
    if (queue.previous.isNotEmpty || queue.upcoming.isNotEmpty) {
      _recoveringQueueEntry = queue.current?.id;
    }
    await _playTrack(items[index]);
    final entry = queue.current;
    if (entry != null && _recoveringQueueEntry == entry.id) {
      await _continueExhaustedDiscovery(entry);
    }
  }

  int? _recoveringQueueEntry;
  PlaybackRequest? _queuedPossible;
  final _failedQueueEntries = <int>{};
  final _attemptedQueueSources = <(String, String)>{};

  void _resetQueueRecovery() {
    _recoveringQueueEntry = null;
    _failedQueueEntries.clear();
    _clearQueueAttempts();
  }

  void _clearQueueAttempts() {
    _attemptedQueueSources.clear();
    _queuedPossible = null;
  }

  Future<bool> _tryQueuedPossible(QueueEntry entry) async {
    final generation = _generation;
    final discoveryEpoch = _discoveryEpoch;
    bool enabled;
    try {
      enabled = await ref.read(possibleQueueFallbackProvider.future);
    } catch (_) {
      enabled = true;
    }
    if (!enabled ||
        !_current(generation) ||
        discoveryEpoch != _discoveryEpoch ||
        _recoveringQueueEntry != entry.id ||
        _pauseRequested) {
      return false;
    }
    final policy = ref.read(providerPolicyControllerProvider);
    final discovery = ref.read(playbackDiscoveryProvider);
    if (discovery.item?.links.entries.any((link) =>
        policy.enabled.contains(link.key) && entry.item.links[link.key] == link.value) != true) {
      return false;
    }
    final candidate = discovery.possibleSources.where((source) =>
        source.id.isNotEmpty && canPlaySource(source.provider, source.url, policy.enabled) &&
        !_attemptedQueueSources.contains((source.provider, source.url))).firstOrNull;
    if (candidate == null) return false;
    final request = _queuedPossible = PlaybackRequest(
      MusicItem(kind: MusicKind.track, name: candidate.title, artists: candidate.artists,
        links: {candidate.provider: candidate.url},
        source: {'artwork': {candidate.provider: candidate.artwork}}),
      PlaybackSource(candidate.provider, candidate.url, nativeId: candidate.id),
      possible: true,
    );
    await _start(request, sourceMode: SourceSelectionMode.automatic);
    return true;
  }

  Future<void> _advanceQueue() async {
    final next = ref.read(musicQueueProvider.notifier)
        .advance(_automaticQueueEligible, excluded: _failedQueueEntries);
    _recoveringQueueEntry = next?.id;
    _clearQueueAttempts();
    if (next == null) {
      if (_startupOpeningGeneration == null) _endAbandonedStartup();
      return;
    }
    await _playTrack(next.item);
    await _continueExhaustedDiscovery(next);
  }

  Future<void> _continueExhaustedDiscovery(QueueEntry entry) async {
    if (_disposed ||
        _pauseRequested ||
        _recoveringQueueEntry != entry.id ||
        !ref.read(playbackDiscoveryProvider).exhausted) {
      return;
    }
    final generation = _generation;
    final discoveryEpoch = _discoveryEpoch;
    if (await _tryQueuedPossible(entry)) return;
    if (!_current(generation) ||
        discoveryEpoch != _discoveryEpoch ||
        _recoveringQueueEntry != entry.id ||
        _pauseRequested) {
      return;
    }
    _failedQueueEntries.add(entry.id);
    await _advanceQueue();
  }

  Future<void> _continueFailedQueueEntry(int generation, PlaybackRequest request) async {
    final queueEntry = ref.read(musicQueueProvider).current;
    if (queueEntry == null || queueEntry.id != _recoveringQueueEntry ||
        !_queueMatches(request) || (request.possible && !identical(request, _queuedPossible)) ||
        state.sourceMode != SourceSelectionMode.automatic) {
      return;
    }
    final policy = ref.read(providerPolicyControllerProvider);
    final discovery = _discoveryWork;
    if (discovery != null) {
      try {
        await discovery.timeout(const Duration(seconds: 5));
      } catch (_) {
        // Existing discovery is optional and bounded.
      }
    }
    if (!_current(generation) || _pauseRequested ||
        !identical(policy, ref.read(providerPolicyControllerProvider)) ||
        ref.read(musicQueueProvider).current?.id != queueEntry.id ||
        _recoveringQueueEntry != queueEntry.id ||
        state.sourceMode != SourceSelectionMode.automatic) {
      return;
    }
    final item = _switchItem(request);
    final alternate = (request.possible ? const <PlaybackSource>[] : verifiedPlaybackSources(item, policy))
        .where((source) => !_attemptedQueueSources.contains((source.provider, source.url)))
        .firstOrNull;
    if (alternate != null) {
      await _start(PlaybackRequest(item, alternate));
      return;
    }
    if (await _tryQueuedPossible(queueEntry)) return;
    if (!_current(generation) ||
        _pauseRequested ||
        !identical(policy, ref.read(providerPolicyControllerProvider)) ||
        _recoveringQueueEntry != queueEntry.id) {
      return;
    }
    _failedQueueEntries.add(queueEntry.id);
    await _advanceQueue();
  }

  Future<void> nextTrack({bool automatic = false}) async {
    if (_disposed || (automatic && _pauseRequested)) return;
    final queue = ref.read(musicQueueProvider);
    if (automatic && queue.repeat == QueueRepeat.one && state.request != null && _enabled(state.request!)) {
      await _start(state.request!, sourceMode: state.sourceMode);
      return;
    }
    _resetQueueRecovery();
    await _advanceQueue();
  }

  Future<void> previousTrack() async {
    if (_disposed) return;
    _resetQueueRecovery();
    final next = ref.read(musicQueueProvider.notifier).back(_automaticQueueEligible);
    _recoveringQueueEntry = next?.id;
    if (next != null) {
      await _playTrack(next.item);
      await _continueExhaustedDiscovery(next);
    }
  }

  bool _queueMatches(PlaybackRequest? request) {
    final item = ref.read(musicQueueProvider).current?.item;
    if (request != null && identical(request, _queuedPossible) &&
        ref.read(musicQueueProvider).current?.id == _recoveringQueueEntry) {
      return true;
    }
    return item != null && request != null &&
        sharesPlaybackIdentity(item, request.item);
  }

  Future<void> _playTrack(MusicItem seed, {bool retryDiscovery = false}) async {
    final item = _withLocalAttachment(seed);
    if (item.kind != MusicKind.track) return;
    final policy = ref.read(providerPolicyControllerProvider);
    final source = selectPlaybackSource(item, policy);
    final mayFind = canDiscoverPlayback(item, policy) &&
        ref.read(playbackDiscoveryEntryProvider) != null;
    if (source == null && !mayFind) return;
    final pending = ref.read(playbackDiscoveryProvider);
    final prior = _discoverySeed;
    final sameSeed = prior != null && mapEquals(prior.links, item.links);
    if (!retryDiscovery && sameSeed && pending.finding) return;
    final active = state.request;
    if (source != null && state.loading && active != null && !active.possible &&
        active.source.provider == source.provider && active.source.url == source.url &&
        matchesPlaybackRow(item, active)) {
      return;
    }
    _pauseRequested = false;
    final discoveryWindow = source == null ? _startupWindow : null;
    // Supersede previous preparation without treating this new occurrence as
    // a Stop. It must still recover or advance if discovery is exhausted.
    // Leave an already working session audible while looking for a source.
    if (source == null && (state.loading || state.switchingQuality)) {
      _startupOpeningGeneration = null;
      unawaited(_clearActivePlayback(deactivate: discoveryWindow == null));
    } else {
      _detachDiscovery();
      cancelSourceSwitch();
    }
    if (source != null) {
      final possible = item.source['candidate'] == true;
      final start = _start(PlaybackRequest(item, source, possible: possible),
          sourceMode: possible ? SourceSelectionMode.manual : SourceSelectionMode.automatic);
      // Discovery is optional even when the chosen source is a local file.
      // A standalone import never enters the online matcher.
      unawaited(_discover(item, finding: false, retry: false));
      await start;
    } else {
      final epoch = _discoveryEpoch;
      final generation = _generation;
      if (discoveryWindow != null) {
        await discoveryWindow.ready;
        if (!_current(generation) ||
            epoch != _discoveryEpoch ||
            !identical(_startupWindow, discoveryWindow)) {
          return;
        }
      }
      await _discover(item, finding: true, retry: retryDiscovery);
      if (discoveryWindow != null &&
          identical(_startupWindow, discoveryWindow) &&
          _current(generation) &&
          epoch == _discoveryEpoch &&
          _recoveringQueueEntry == null) {
        _endAbandonedStartup();
      }
    }
  }

  /// An individual link may be played explicitly without asserting that
  /// its recording matches any other link in the row.
  Future<void> playDirectSource(MusicItem item, String provider, String url) async {
    final policy = ref.read(providerPolicyControllerProvider);
    if (item.kind != MusicKind.track || item.links[provider] != url ||
        !canPlaySource(provider, url, policy.enabled)) {
      return;
    }
    final uri = Uri.parse(url);
    final id = uri.queryParameters['v'] ?? uri.pathSegments.lastOrNull;
    if (id == null || id.isEmpty) return;
    await playPossible(
      provider: provider,
      id: id,
      url: url,
      title: item.name,
      artists: item.artists,
      artwork: artworkList((item.source['artwork'] as Map?)?[provider]),
    );
  }

  /// A possible source is explicitly selected, retaining its own native ID,
  /// title, and artist. This never updates canonical identity or primary links.
  Future<void> playPossible({
    required String provider,
    required String id,
    required String url,
    required String title,
    required List<String> artists,
    List<Json> artwork = const [],
  }) async {
    final policy = ref.read(providerPolicyControllerProvider);
    if (id.isEmpty || !canPlaySource(provider, url, policy.enabled)) return;
    final discovery = ref.read(playbackDiscoveryProvider);
    if (discovery.finding || !discovery.possibleSources.any((source) =>
        source.provider == provider && source.id == id && source.url == url)) {
      _detachDiscovery();
    }
    final source = PlaybackSource(provider, url, nativeId: id);
    // An explicit possible source is a new single-track context, not an alias.
    ref.read(musicQueueProvider.notifier).start([
      MusicItem(kind: MusicKind.track, name: title, artists: artists, links: {provider: url},
        source: const {'candidate': true}),
    ], 0);
    await _start(
      PlaybackRequest(
        MusicItem(
          kind: MusicKind.track,
          name: title,
          artists: artists,
          links: {provider: url},
          source: {
            if (artwork.isNotEmpty) 'artwork': {provider: artwork},
          },
        ),
        source,
        possible: true,
      ),
      sourceMode: SourceSelectionMode.manual,
    );
  }

  bool _enabled(PlaybackRequest request) => canPlaySource(
    request.source.provider,
    request.source.url,
    ref.read(providerPolicyControllerProvider).enabled,
  );

  Future<void> _start(
    PlaybackRequest request, {
    PlaybackVariant? alternate,
    Stopwatch? requestClock,
    SourceSelectionMode? sourceMode,
  }) {
    if (_recoveringQueueEntry != null &&
        ref.read(musicQueueProvider).current?.id == _recoveringQueueEntry &&
        _queueMatches(request)) {
      _attemptedQueueSources.add((request.source.provider, request.source.url));
    }
    if (alternate == null && requestClock == null) {
      _listening?.begin();
    } else {
      _listening?.discontinuity();
    }
    _cancelQualitySwitch();
    _cancelSourceSwitch();
    _pauseRequested = false;
    if (alternate == null) {
      _recoveryUsed = false;
    }
    final generation = ++_generation;
    // Only natural completion may acquire a handoff task. A cold Play
    // must not request a startup lease that did not fix initial extraction.
    final startupWindow = _startupWindow;
    if (startupWindow != null) _startupOpeningGeneration = generation;
    // Start reading preferences before resolving media; not a provider request.
    final preference = ref.read(qualityPreferenceProvider.future).then<void>((_) {},
        onError: (Object _, StackTrace _) {});
    final attempt = Stopwatch()..start();
    final startup = requestClock ?? attempt;
    var readyLogged = false;
    void logReady(PlaybackSnapshot snapshot) {
      if (readyLogged || !snapshot.ready || !snapshot.playing) return;
      readyLogged = true;
      debugDiagnostic(
        'playback.timing',
        () => 'stage=first_ready elapsed_ms=${startup.elapsedMilliseconds} '
            'attempt_ms=${attempt.elapsedMilliseconds} '
            'provider=${playbackProviderLabel(request.source.provider)} '
            'fallback=${alternate != null}',
      );
    }

    String? startupFallbackError;
    if (alternate == null) _variants = const [];
    state = PlaybackView(
      phase: alternate == null
          ? PlaybackPhase.extracting
          : PlaybackPhase.opening,
      request: request,
      volume: state.volume,
      sourceMode: sourceMode ?? (alternate != null ? state.sourceMode : SourceSelectionMode.automatic),
    );
    return _enqueue(() async {
      if (!_current(generation)) return;
      var stage = 'playback.release_previous';
      PlaybackBackend? staged;
      ({Object error, StackTrace stack})? initializationFailure;
      try {
        if (startupWindow != null) await startupWindow.ready;
        if (!_current(generation)) return;
        // iOS must not drop an active audio session between queued tracks.
        // The bounded preparation window covers the gap with no audible audio.
        await _release(deactivate: startupWindow == null);
        if (!_current(generation)) return;
        stage = 'playback.source_policy';
        if (!_enabled(request)) {
          throw const ExtractionException('provider_disabled');
        }
        final PlaybackVariant? variant;
        PlaybackVariant? fallback;
        final DateTime now;
        if (alternate == null) {
          // Begin native initialization while the resolver is working. Until
          // selection succeeds, the staged player has no URL or relay session.
          // Preserve extraction/format errors if initialization also fails.
          stage = 'player.initialize';
          try {
            staged = ref.read(playbackBackendFactoryProvider)();
          } catch (error, stack) {
            initializationFailure = (error: error, stack: stack);
          }
          stage = 'extraction';
          final source = (request.source.provider, request.source.url);
          final recent = _recentMedia;
          final time = DateTime.now().toUtc();
          final reuse =
              request.source.provider != localTrackProvider && recent != null &&
              source == _recentSource &&
              time.difference(recent.extractedAt) <
                  const Duration(minutes: 1) &&
              !recent.formats.any((format) => format.needsRefresh(time));
          debugDiagnostic(
            stage,
            () =>
                '${reuse ? "reused" : "started"} provider=${playbackProviderLabel(request.source.provider)}',
          );
          final media = reuse
              ? recent
              : await _resolveRequest(request);
          if (!_current(generation)) return;
          stage = 'playback.source_policy';
          if (!_enabled(request)) {
            throw const ExtractionException('provider_disabled');
          }
          stage = 'playback.format_selection';
          // Resolve the saved preference in parallel with extraction where
          // possible; storage failure falls back to Best without blocking play.
          await preference;
          if (!_current(generation) || !_enabled(request)) return;
          now = DateTime.now().toUtc();
          _variants = _eligibleVariants(media, request, now);
          variant = _variants.firstOrNull;
          if (variant == null && media.previewOnly) {
            throw const ExtractionException('preview_only');
          }
          if (!reuse && variant != null && media.cookieFile == null) {
            _forgetResolution();
            _recentSource = source;
            _recentMedia = media;
            _expiry = Timer(const Duration(minutes: 1), _forgetResolution);
          }
          if (variant != null && !variant.format.isHls && _isYouTube(request)) {
            fallback = _variants
                .where(
                  (choice) =>
                      choice.quality.mode == PlaybackMode.audio &&
                      choice.format.isHls,
                )
                .firstOrNull;
          }
          if (kDebugMode && !reuse) {
            debugDiagnostic(
              'extraction',
              () =>
                  'completed formats=${media.formats.length} warnings=${media.warnings.length} '
                  'cookie_file=${media.cookieFile != null} '
                  'drm=${media.raw['has_drm'] != null && media.raw['has_drm'] != false}',
            );
            for (final candidate in media.formats) {
              logPlaybackFormat('extraction.format', candidate, now);
            }
          }
        } else {
          stage = 'playback.format_selection';
          now = DateTime.now().toUtc();
          variant = alternate.needsRefresh(now) ? null : alternate;
        }
        if (variant == null) throw const ExtractionException('no_formats');
        debugDiagnostic(
          'playback.timing',
          () => 'stage=${alternate == null ? "resolve_ready" : "fallback_ready"} '
              'elapsed_ms=${startup.elapsedMilliseconds} '
              'attempt_ms=${attempt.elapsedMilliseconds} '
              'provider=${playbackProviderLabel(request.source.provider)}',
        );
        final format = variant.format;
        if (kDebugMode) {
          logPlaybackFormat(
            'playback.selected provider=${playbackProviderLabel(request.source.provider)}',
            format,
            now,
          );
        }
        state = state.copyWith(
          phase: PlaybackPhase.opening,
          qualities: _qualityChoices(_variants),
          quality: variant.quality,
        );
        stage = 'player.initialize';
        if (initializationFailure case final failure?) {
          Error.throwWithStackTrace(failure.error, failure.stack);
        }
        final backend = staged ?? ref.read(playbackBackendFactoryProvider)();
        staged = null;
        _backend = backend;
        _observeBackend(
          backend,
          generation,
          request,
          fallback: fallback,
          requestClock: startup,
          onSnapshot: logReady,
        );
        stage = 'playback.audio_session';
        if (await _background?.activate() == false) {
          throw StateError('Audio focus unavailable');
        }
        if (!_current(generation)) return;
        stage = 'playback.backend_open';
        _reserveLocalAssets(backend, variant);
        if (variant.quality.mode == PlaybackMode.video) {
          if (backend is! VideoPlaybackBackend) {
            throw StateError('Video playback unavailable');
          }
          await backend.openVideo(
            format,
            audio: variant.audio,
            volume: state.volume,
          );
          await _syncVideoRendering(backend, PlaybackMode.video);
        } else {
          await backend.open(format, volume: state.volume);
        }
        if (!_current(generation)) {
          stage = 'playback.release_obsolete';
          await _release();
          return;
        }
        stage = 'playback.source_policy';
        if (!_enabled(request)) {
          throw const ExtractionException('provider_disabled');
        }
        stage = 'playback.activate';
        final snapshot = backend.snapshot;
        logReady(snapshot);
        _publishSnapshot(snapshot);
      } on ExtractionException catch (error, stack) {
        debugDiagnosticError(
          stage,
          error,
          stack,
          category: switch (error.code) {
            'no_formats' || 'unsupported_source' => 'unsupported_format',
            'network_timeout' || 'timeout' => 'network_timeout',
            'network_error' || 'tls_error' => 'network_error',
            'http_error' ||
            'service_unavailable' ||
            'access_denied' ||
            'rate_limited' => 'upstream_http_error',
            'provider_disabled' || 'policy_changed' => 'source_policy',
            _ => 'extraction_error',
          },
          code:
              error.code == 'engine_failed' ||
                  error.message != const ExtractionException('').message
              ? error.code
              : null,
        );
        if (request.source.provider == 'SC' &&
            !request.possible &&
            state.sourceMode == SourceSelectionMode.automatic &&
            !_pauseRequested &&
            (error.code == 'preview_only' || error.code == 'geo_restricted')) {
          startupFallbackError = error.code;
        } else {
          _fail(generation, request, error.code);
        }
      } catch (error, stack) {
        debugDiagnosticError(
          stage,
          error,
          stack,
          category: switch ((stage, error)) {
            ('player.initialize', _) => 'player_initialization_error',
            ('extraction', TimeoutException()) => 'network_timeout',
            (
              'extraction',
              SocketException() || TlsException() || HttpException(),
            ) =>
              'network_error',
            ('extraction', _) => 'extraction_error',
            ('playback.format_selection', _) => 'format_selection_error',
            _ => 'playback_error',
          },
        );
        _fail(generation, request, 'playback_failed');
      } finally {
        // A failed, disabled or superseded extraction never promotes its
        // staged backend. Dispose it before the serialized queue advances.
        try {
          await _disposeBackend(staged);
        } catch (error, stack) {
          debugDiagnosticError(
            'player.dispose_staged',
            error,
            stack,
            category: 'player_error',
          );
        }
      }
    }).then((_) async {
      final code = startupFallbackError;
      if (code == null || !_current(generation)) return;
      bool mayFallback() => _enabled(request) && !_pauseRequested &&
          state.sourceMode == SourceSelectionMode.automatic;
      if (!mayFallback()) {
        _fail(generation, request, code);
        return;
      }
      PlaybackSource? verifiedAlternate() =>
          verifiedPlaybackSources(_switchItem(request),
              ref.read(providerPolicyControllerProvider))
              .where((source) => source.provider != request.source.provider &&
                  !_attemptedQueueSources.contains((source.provider, source.url)))
              .firstOrNull;
      var next = verifiedAlternate();
      final discoveryWork = _discoveryWork;
      if (next == null && code == 'geo_restricted' && discoveryWork != null) {
        // Give the existing identity lookup a short window to verify a
        // different provider's exact recording without issuing new requests.
        await discoveryWork.timeout(const Duration(seconds: 5)).then<void>(
            (_) {}, onError: (Object _, StackTrace _) {});
        if (!_current(generation)) return;
        next = verifiedAlternate();
      }
      if (next == null || !mayFallback()) {
        _fail(generation, request, code);
        return;
      }
      // Start one alternate after the unopened player has been disposed.
      await _start(PlaybackRequest(_switchItem(request), next),
          requestClock: startup, sourceMode: SourceSelectionMode.automatic);
    });
  }

  bool _isYouTube(PlaybackRequest request) =>
      const {'YM', 'Y'}.contains(request.source.provider);

  List<PlaybackVariant> _eligibleVariants(
    ExtractedMedia media,
    PlaybackRequest request,
    DateTime now,
  ) {
    if (request.source.provider == localTrackProvider) {
      return [
        for (final format in media.formats)
          if (format.appOwnedFile != null)
            PlaybackVariant(
              PlaybackQuality(
                mode: format.kind == MediaFormatKind.audio ? PlaybackMode.audio : PlaybackMode.video,
                codec: format.isHls ? null : format.extension,
                hls: format.isHls,
                bitrate: format.audioBitrate,
                height: format.raw['height'] as int?,
                localReference: format.raw['local_reference'] as String?,
              ),
              format,
              audio: _offlineCompanion(media, request, format),
            ),
      ];
    }
    return playbackVariants(media, now, video: _isYouTube(request),
        profile: ref.read(devicePlaybackProfileProvider),
        preference: ref.read(qualityPreferenceProvider).value ?? QualityPreference.best);
  }

  MediaFormat? _offlineCompanion(
    ExtractedMedia media, PlaybackRequest request, MediaFormat video,
  ) {
    if (video.kind != MediaFormatKind.video) return null;
    final map = ref.read(localTrackAttachmentsProvider).asData?.value;
    final reference = video.raw['local_reference'];
    final duration = video.raw['duration_ms'];
    if (map == null || reference is! String || duration is! int || duration <= 0) {
      return null;
    }
    final versions = offlineAttachmentVersions(map);
    final itemAnchors = attachmentAnchors(request.item);
    final anchors = itemAnchors.map((a) => a.key).toSet();
    final videoSlots = versions.where((v) =>
        anchors.contains(v.anchorKey) && v.reference == reference &&
        v.slot?.mode == 'video');
    bool samePage(AttachmentQualitySlot a, AttachmentQualitySlot b) =>
        a.provider == b.provider && a.page == b.page;
    bool exactItemPage(AttachmentQualitySlot slot) =>
        itemAnchors.any((anchor) =>
            anchor.provider == slot.provider && anchor.url == slot.page);
    final candidates = <(MediaFormat, bool, num)>[];
    for (final audio in media.formats) {
      final audioDuration = audio.raw['duration_ms'];
      if (audio.kind != MediaFormatKind.audio || audio.appOwnedFile == null ||
          audioDuration is! int || audioDuration <= 0 ||
          (audioDuration - duration).abs() > 1000) {
        continue;
      }
      final slots = versions.where((v) =>
          v.reference == audio.raw['local_reference'] && v.slot?.mode == 'audio' &&
          videoSlots.any((picture) =>
              picture.anchorKey == v.anchorKey &&
              (samePage(picture.slot!, v.slot!) ||
                  (picture.slot!.provider != v.slot!.provider &&
                      exactItemPage(picture.slot!) && exactItemPage(v.slot!)))));
      if (slots.isEmpty) continue;
      final sameProvider = slots.any((sound) =>
          videoSlots.any((picture) => picture.anchorKey == sound.anchorKey &&
              samePage(picture.slot!, sound.slot!)));
      // Rank actual measured audio bitrate before the selected slot hint.
      final rate = audio.audioBitrate ?? slots.map((v) => v.slot!.bitrate ?? 0)
          .reduce((a, b) => a > b ? a : b);
      candidates.add((audio, sameProvider, rate));
    }
    candidates.sort((a, b) {
      if (a.$2 != b.$2) return a.$2 ? -1 : 1;
      final rate = b.$3.compareTo(a.$3);
      return rate != 0 ? rate : a.$1.url.path.compareTo(b.$1.url.path);
    });
    return candidates.firstOrNull?.$1;
  }

  List<PlaybackQuality> _qualityChoices(List<PlaybackVariant> variants) =>
      List.unmodifiable(variants.map((variant) => variant.quality));

  void _observeBackend(
    PlaybackBackend backend,
    int generation,
    PlaybackRequest request, {
    PlaybackVariant? fallback,
    Stopwatch? requestClock,
    void Function(PlaybackSnapshot)? onSnapshot,
  }) {
    bool active() => _current(generation) && identical(_backend, backend);
    _updates = backend.updates.listen((snapshot) {
      if (active()) {
        onSnapshot?.call(snapshot);
        _publishSnapshot(snapshot);
      }
    });
    _errors = backend.errors.listen((failure) {
      if (!active()) return;
      _listening?.discontinuity();
      if (failure == PlaybackFailure.initialFormatForbidden &&
          fallback != null &&
          _enabled(request) &&
          !fallback.needsRefresh(DateTime.now().toUtc())) {
        debugDiagnostic(
          'playback.format_fallback',
          () => 'status=403 from=direct to=hls',
        );
        unawaited(
          _start(request, alternate: fallback, requestClock: requestClock),
        );
        return;
      }
      if (failure == PlaybackFailure.accessDenied) {
        _fail(generation, request, 'access_denied');
        return;
      }
      if (failure == PlaybackFailure.transientUpstream) {
        if (state.recovering) return;
        _recoverTransient(generation, request);
        return;
      }
      _fail(generation, request, 'playback_failed');
    });
  }

  void _cancelQualitySwitch() {
    final cancel = _qualityCancel;
    if (cancel == null || cancel.isCompleted) return;
    cancel.complete();
    // A refresh can still be waiting on the extractor. Stop audible playback
    // immediately when the user leaves this session.
    final backend = _backend;
    if (backend != null) {
      unawaited(
        backend.pause().catchError((Object error, StackTrace stack) {
          debugDiagnosticError(
            'playback.quality_cancel',
            error,
            stack,
            category: 'player_control_error',
          );
        }),
      );
    }
  }

  /// Only an already-resolved, exact current rendition may prefill the
  /// editable download field. No extraction, refresh, headers or persistence.
  Uri? extractedLinkForQuality(PlaybackRequest request, PlaybackQuality quality) {
    if (!identical(state.request, request) || qualityDownloadTargetFor(request) == null ||
        !_enabled(request) ||
        state.phase != PlaybackPhase.active || state.switchingSource ||
        state.switchingQuality || state.recovering) {
      return null;
    }
    final format = _variants.where((v) => identical(v.quality, quality))
        .firstOrNull?.format;
    if (format == null || format.appOwnedFile != null || format.hasDrm ||
        format.isPreview) {
      return null;
    }
    final url = format.url;
    if (url.scheme != 'https' || url.host.isEmpty || url.userInfo.isNotEmpty ||
        url.hasFragment) {
      return null;
    }
    return url;
  }

  Future<void> switchQuality(PlaybackQuality quality, {bool restart = false}) {
    final view = state;
    final playing = _backend;
    final variant = _variants
        .where((item) => identical(item.quality, quality))
        .firstOrNull;
    if (view.phase != PlaybackPhase.active ||
        view.switchingQuality || view.switchingSource || view.recovering ||
        view.quality == quality ||
        (restart && !identical(view.rejectedQuality, quality)) ||
        variant == null ||
        playing == null) {
      return Future.value();
    }
    if (ref.read(playbackDiscoveryProvider).finding) {
      _detachDiscovery();
    }
    final request = view.request!;
    final generation = _generation;
    final cancel = _qualityCancel = Completer<void>();
    state = view.copyWith(switchingQuality: true, qualitySwitchFailed: false, pendingQuality: quality);
    return _enqueue(() async {
      bool current() => _current(generation) && !cancel.isCompleted &&
          identical(playing, _backend) && state.phase == PlaybackPhase.active;
      PlaybackBackend? candidate;
      StreamSubscription<PlaybackFailure>? failure;
      var pausedPrevious = false;
      var timelineMismatch = false;
      try {
        if (!current() || !_enabled(request)) return;
        var selected = variant;
        var variants = _variants;
        final now = DateTime.now().toUtc();
        if (selected.needsRefresh(now)) {
          final media = await _resolveRequest(request);
          if (!current() || !_enabled(request)) return;
          variants = _eligibleVariants(media, request, DateTime.now().toUtc());
          final refreshed = variants.where(selected.matches).firstOrNull;
          if (refreshed == null) return;
          selected = refreshed;
        }
        candidate = ref.read(playbackBackendFactoryProvider)();
        final prospective = candidate;
        final rejected = Completer<void>();
        failure = prospective.errors.listen((_) {
          if (!rejected.isCompleted) rejected.complete();
        });
        final interrupted = Future.any([cancel.future, rejected.future]);
        _reserveLocalAssets(prospective, selected);
        if (selected.quality.mode == PlaybackMode.video) {
          if (prospective is! VideoPlaybackBackend) return;
          await prospective.openVideo(
            selected.format,
            audio: selected.audio,
            volume: 0,
          );
        } else {
          await prospective.open(selected.format, volume: 0);
        }
        if (!current() ||
            rejected.isCompleted ||
            !await _awaitSnapshot(prospective, (s) => s.ready, interrupted)) {
          return;
        }

        // Keep the working stream audible while the replacement loads muted.
        await prospective.pause();
        if (!current() || rejected.isCompleted ||
            !await _awaitSnapshot(prospective, (s) => !s.playing, interrupted)) {
          return;
        }
        if (!restart && !compatiblePlaybackTimeline(playing.snapshot, prospective.snapshot)) {
          timelineMismatch = true;
          return;
        }
        final wasPlaying = playing.snapshot.playing;
        if (wasPlaying) {
          pausedPrevious = true;
          await playing.pause();
          if (!await _awaitSnapshot(playing, (s) => !s.playing, interrupted)) {
            return;
          }
        }
        if (!current() || rejected.isCompleted) return;
        final target = restart ? Duration.zero : playing.snapshot.position;
        if (target > Duration.zero || (restart && prospective.snapshot.position > const Duration(milliseconds: 250))) {
          await prospective.seek(target);
          if (!await _awaitSnapshot(
            prospective,
            (s) => (s.position - target).inMilliseconds.abs() <= 250,
            interrupted,
          )) {
            return;
          }
        }
        if (!current() || rejected.isCompleted || !_enabled(request) ||
            selected.needsRefresh(DateTime.now().toUtc())) {
          return;
        }
        await _syncVideoRendering(prospective, selected.quality.mode);
        if (!current() || rejected.isCompleted || !_enabled(request)) return;
        await prospective.setVolume(state.volume);
        if (wasPlaying) await prospective.play();
        if (!current() || rejected.isCompleted) return;

        final previousUpdates = _updates;
        final previousErrors = _errors;
        _backend = prospective;
        candidate = null;
        _variants = variants;
        _observeBackend(prospective, generation, request);
        state = state.copyWith(
          qualities: _qualityChoices(variants),
          quality: selected.quality,
          switchingQuality: false,
        );
        _publishSnapshot(prospective.snapshot);
        debugDiagnostic(
          'playback.quality_switch',
          () =>
              'selected mode=${selected.quality.mode.name} codec=${selected.quality.codec ?? 'unknown'}',
        );
        try {
          await previousUpdates?.cancel();
          await previousErrors?.cancel();
        } finally {
          await _disposeBackend(playing);
        }
      } catch (error, stack) {
        debugDiagnosticError(
          'playback.quality_switch',
          error,
          stack,
          category: 'player_error',
        );
      } finally {
        try {
          await failure?.cancel();
          await _disposeBackend(candidate);
        } finally {
          try {
            if (_current(generation) && identical(playing, _backend) && state.switchingQuality) {
              if (current() && pausedPrevious && !_pauseRequested) {
                await playing.play();
              }
              if (_current(generation) && identical(playing, _backend)) {
                debugDiagnostic(
                  'playback.quality_switch',
                  () => 'replacement_unavailable previous_session_retained',
                );
                state = state.copyWith(
                  switchingQuality: false,
                  qualitySwitchFailed: !cancel.isCompleted,
                  rejectedQuality: timelineMismatch && !cancel.isCompleted ? quality : null,
                );
              }
            }
          } catch (error, stack) {
            debugDiagnosticError(
              'playback.quality_restore',
              error,
              stack,
              category: 'player_error',
            );
            _fail(generation, request, 'playback_failed');
          } finally {
            if (identical(_qualityCancel, cancel)) _qualityCancel = null;
          }
        }
      }
    });
  }

  Future<bool> _awaitSnapshot(
    PlaybackBackend backend,
    bool Function(PlaybackSnapshot) matches,
    Future<void> interrupted,
  ) async {
    if (matches(backend.snapshot)) return true;
    final ready = Completer<bool>();
    final listener = backend.updates.listen((snapshot) {
      if (!ready.isCompleted && matches(snapshot)) ready.complete(true);
    });
    try {
      return await Future.any([
        ready.future,
        interrupted.then((_) => false),
      ]).timeout(const Duration(seconds: 15), onTimeout: () => false);
    } finally {
      await listener.cancel();
    }
  }

  bool _willContinueOnCompletion(PlaybackRequest? request) {
    if (_startupProtection == null || _pauseRequested || !_queueMatches(request)) {
      return false;
    }
    final queue = ref.read(musicQueueProvider);
    if (queue.repeat == QueueRepeat.one && request != null && _enabled(request)) {
      return true;
    }
    return queue.upcoming.any((entry) => _automaticQueueEligible(entry.item)) ||
        (queue.repeat == QueueRepeat.all &&
            [...queue.previous, ?queue.current]
                .any((entry) => _automaticQueueEligible(entry.item)));
  }

  void _publishSnapshot(PlaybackSnapshot snapshot) {
    final phase = switch (snapshot) {
      PlaybackSnapshot(completed: true) => PlaybackPhase.completed,
      PlaybackSnapshot(ready: false)
          when state.phase == PlaybackPhase.opening =>
        PlaybackPhase.opening,
      _ => PlaybackPhase.active,
    };
    final completed = phase == PlaybackPhase.completed &&
        state.phase != PlaybackPhase.completed;
    final continuing = completed && _willContinueOnCompletion(state.request);
    if (continuing) {
      _startupOpeningGeneration = null;
      _keptCompletionGeneration = _generation;
      _beginPlaybackStartup();
    }
    state = state.copyWith(phase: phase, snapshot: snapshot);
    if (_startupOpeningGeneration == _generation && snapshot.ready &&
        snapshot.playing && !snapshot.buffering && !snapshot.completed) {
      _endPlaybackStartup();
    }
    final recorder = _listening;
    final request = state.request;
    final backend = _backend;
    if (recorder != null && request != null && backend != null) {
      recorder.sample(request, snapshot, backend, enabled: _enabled(request));
    }
    if (continuing) {
      // Do not deactivate the iOS audio session before the queue handoff.
      // nextTrack enqueues its own backend work without awaiting this callback.
      unawaited(nextTrack(automatic: true));
    } else if (completed) {
      _endAbandonedStartup();
      final generation = _generation;
      unawaited(_enqueue(() async {
        if (_current(generation) && state.phase == PlaybackPhase.completed) {
          await _background?.deactivate();
        }
      }).then((_) {
        // Never await a new _start inside the serialized engine operation.
        if (_current(generation) && state.phase == PlaybackPhase.completed && _queueMatches(state.request)) {
          unawaited(nextTrack(automatic: true));
        }
      }));
    }
  }

  void _fail(int generation, PlaybackRequest request, String code) {
    if (!_current(generation)) return;
    _listening?.end();
    _cancelQualitySwitch();
    _cancelSourceSwitch();
    _variants = const [];
    _forgetResolution();
    final failed = ++_generation;
    state = PlaybackView(
      phase: PlaybackPhase.failed,
      request: request,
      volume: state.volume,
      error: code,
      sourceMode: state.sourceMode,
    );
    unawaited(
      _enqueue(() async {
        if (_current(failed)) await _release();
      }).then((_) async {
        if (!_current(failed)) return;
        // A fallback may inherit the window, but being left in failed state
        // must not retain it.
        final window = _startupWindow;
        _startupOpeningGeneration = null;
        try {
          await _continueFailedQueueEntry(failed, request);
        } finally {
          if (_current(failed) && identical(window, _startupWindow)) {
            _endAbandonedStartup();
          }
        }
      }),
    );
  }

  Future<void> retry() async {
    final request = state.request;
    if (request != null &&
        state.phase == PlaybackPhase.failed &&
        _enabled(request)) {
      _forgetResolution();
      await _start(request, sourceMode: state.sourceMode); // Re-extract fresh URLs.
    }
  }

  Future<void> stop({bool clearQueue = true}) {
    _cancelAutoplayWork();
    _resetQueueRecovery();
    if (clearQueue) ref.read(musicQueueProvider.notifier).clear();
    _pauseRequested = true;
    _endPlaybackStartup();
    return _clearActivePlayback();
  }

  Future<void> _clearActivePlayback({bool deactivate = true}) {
    _listening?.end();
    _detachDiscovery();
    _cancelQualitySwitch();
    _cancelSourceSwitch();
    _variants = const [];
    final generation = ++_generation;
    state = PlaybackView(volume: state.volume);
    return _enqueue(() async {
      if (_current(generation)) await _release(deactivate: deactivate);
    });
  }

  Future<void> toggle() {
    final view = state;
    if (view.switchingSource || view.recovering) return pause();
    if (view.switchingQuality) return pause();
    if (view.phase == PlaybackPhase.completed) {
      return _start(view.request!, sourceMode: view.sourceMode);
    }
    if (view.phase != PlaybackPhase.active) return Future.value();
    return view.snapshot.playing ? pause() : play();
  }

  // System media commands are explicit/idempotent, never toggle blindly.
  Future<void> play() => _control((backend) async {
    if (state.phase == PlaybackPhase.active &&
        !state.switchingQuality && !state.switchingSource && !state.recovering &&
        !backend.snapshot.playing &&
        !backend.snapshot.completed) {
      await _playBackend(backend);
    }
  });

  Future<void> pause() {
    _cancelAutoplayWork();
    _pauseRequested = true;
    _endAbandonedStartup();
    if (ref.read(playbackDiscoveryProvider).finding) {
      _detachDiscovery();
    }
    if (state.switchingSource || state.recovering) {
      cancelSourceSwitch();
    }
    if (state.loading) {
      // Do not allow an interrupted initial open to become audible later.
      return stop();
    }
    if (state.switchingQuality) {
      _cancelQualitySwitch();
    }
    return _control((backend) async {
      if (backend.snapshot.playing) {
        await _pauseBackend(backend);
      } else {
        await _background?.deactivate();
      }
    });
  }

  Future<void> _playBackend(PlaybackBackend backend) async {
    final generation = _generation;
    if (await _background?.activate() == false) return;
    if (!_current(generation) || !identical(_backend, backend)) return;
    _pauseRequested = false;
    await backend.play();
  }

  Future<void> _pauseBackend(PlaybackBackend backend) async {
    await backend.pause();
    await _background?.deactivate();
  }

  Future<void> seek(Duration position) => _control((backend) async {
    if (state.switchingQuality || state.switchingSource || state.recovering) {
      return;
    }
    final duration = backend.snapshot.duration;
    if (duration > Duration.zero &&
        position >= Duration.zero &&
        position <= duration) {
      _listening?.suspend();
      try {
        if (backend.snapshot.completed) await backend.pause();
        await backend.seek(position);
      } finally {
        _listening?.resume();
      }
    }
  });

  Future<void> setVolume(double volume) {
    if (!volume.isFinite) return Future.value();
    final target = volume.clamp(0.0, 100.0);
    if (target == state.volume) return Future.value();
    state = state.copyWith(volume: target);
    final generation = _generation;
    return _enqueue(() async {
      if (!_current(generation) || state.volume != target) return;
      try {
        await _backend?.setVolume(target);
      } catch (error, stack) {
        debugDiagnosticError(
          'playback.volume',
          error,
          stack,
          category: 'player_control_error',
        );
      }
    });
  }

  Future<void> _control(Future<void> Function(PlaybackBackend) action) {
    final generation = _generation;
    return _enqueue(() async {
      if (!_current(generation)) return;
      final backend = _backend;
      final request = state.request;
      if ((state.phase != PlaybackPhase.active &&
              state.phase != PlaybackPhase.completed) ||
          backend == null ||
          request == null) {
        return;
      }
      try {
        if (!_enabled(request)) {
          throw const ExtractionException('provider_disabled');
        }
        await action(backend);
        if (_current(generation)) _publishSnapshot(backend.snapshot);
      } catch (error, stack) {
        debugDiagnosticError(
          'playback.control',
          error,
          stack,
          category: 'player_control_error',
        );
        _fail(generation, request, 'playback_failed');
      }
    });
  }
}
