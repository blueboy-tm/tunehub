import 'package:tunehub_core/tunehub_core.dart';
import '../../media_extraction/domain/extracted_media.dart';

class PlaybackSource {
  final String provider;
  final String url;
  final String? nativeId;
  const PlaybackSource(this.provider, this.url, {this.nativeId});
}

class PlaybackRequest {
  final MusicItem item;
  final PlaybackSource source;
  final bool possible;
  const PlaybackRequest(this.item, this.source, {this.possible = false});
}

class PlaybackSnapshot {
  final Duration _position, _duration, _buffered;
  final bool _playing, _buffering;
  final bool ready, completed;
  const PlaybackSnapshot({
    Duration position = Duration.zero,
    Duration duration = Duration.zero,
    Duration buffered = Duration.zero,
    bool playing = false,
    bool buffering = false,
    this.ready = false,
    this.completed = false,
  }) : _position = position,
       _duration = duration,
       _buffered = buffered,
       _playing = playing,
       _buffering = buffering;

  Duration get duration => _duration.isNegative ? Duration.zero : _duration;
  Duration get position =>
      completed && duration > Duration.zero ? duration : _bounded(_position);
  Duration get buffered => _bounded(_buffered);
  bool get playing => !completed && _playing;
  bool get buffering => !completed && _buffering;

  Duration _bounded(Duration value) {
    if (value.isNegative) return Duration.zero;
    if (duration > Duration.zero && value > duration) return duration;
    return value;
  }
}

/// Only ephemeral formats cross this boundary. No persistent media URLs.
abstract interface class PlaybackBackend {
  PlaybackSnapshot get snapshot;
  Stream<PlaybackSnapshot> get updates;
  Stream<PlaybackFailure> get errors;
  Future<void> open(MediaFormat format, {double volume = 100});
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
  Future<void> dispose();
}

abstract interface class VideoPlaybackBackend implements PlaybackBackend {
  Future<void> openVideo(
    MediaFormat video, {
    MediaFormat? audio,
    required double volume,
  });
}

/// Optional native capability: change video decoding without touching audio,
/// transport, relay ownership or playback position.
abstract interface class VideoRenderingBackend implements VideoPlaybackBackend {
  Future<void> setVideoRendering(bool visible);
}

enum PlaybackMode { audio, video }

/// Display metadata only. Stream URLs and request credentials stay private.
class PlaybackQuality {
  const PlaybackQuality({
    required this.mode,
    this.codec,
    this.bitrate,
    this.height,
    this.localReference,
    this.hls = false,
    this.renditionId,
    this.distinguishRendition = false,
    this.downloadEligible = true,
  });

  final PlaybackMode mode;
  final String? codec;
  final num? bitrate;
  final int? height;
  final String? localReference;
  final bool hls;
  final String? renditionId;
  final bool distinguishRendition, downloadEligible;
}

enum PlaybackFailure {
  playerError,
  initialFormatForbidden,
  accessDenied,
  transientUpstream,
}

enum SourceSelectionMode { automatic, manual }

enum SourceSwitchIssue { unavailable, timelineMismatch }

enum PlaybackPhase { idle, extracting, opening, active, completed, failed }

class PlaybackView {
  final PlaybackPhase phase;
  final PlaybackRequest? request;
  final PlaybackSnapshot snapshot;
  final double volume;
  final String? error;
  final List<PlaybackQuality> qualities;
  final PlaybackQuality? quality;
  final bool switchingQuality, qualitySwitchFailed;
  final PlaybackQuality? pendingQuality, rejectedQuality;
  final SourceSelectionMode sourceMode;
  final PlaybackSource? pendingSource, rejectedSource;
  final SourceSwitchIssue? sourceIssue;
  final String? sourceFailureCode;
  final bool recovering;
  bool get switchingSource => pendingSource != null;
  const PlaybackView({
    this.phase = PlaybackPhase.idle,
    this.request,
    this.snapshot = const PlaybackSnapshot(),
    this.volume = 100,
    this.error,
    this.qualities = const [],
    this.quality,
    this.switchingQuality = false,
    this.qualitySwitchFailed = false,
    this.pendingQuality,
    this.rejectedQuality,
    this.sourceMode = SourceSelectionMode.automatic,
    this.pendingSource,
    this.rejectedSource,
    this.sourceIssue,
    this.sourceFailureCode,
    this.recovering = false,
  });

  bool get canSeek =>
      !switchingQuality &&
      !switchingSource &&
      !recovering &&
      (phase == PlaybackPhase.active || phase == PlaybackPhase.completed) &&
      snapshot.duration > Duration.zero;

  bool get loading =>
      phase == PlaybackPhase.extracting || phase == PlaybackPhase.opening;

  PlaybackView copyWith({
    PlaybackPhase? phase,
    PlaybackSnapshot? snapshot,
    double? volume,
    List<PlaybackQuality>? qualities,
    PlaybackQuality? quality,
    bool? switchingQuality,
    bool? qualitySwitchFailed,
    PlaybackQuality? pendingQuality,
    PlaybackQuality? rejectedQuality,
    SourceSelectionMode? sourceMode,
    PlaybackSource? pendingSource,
    PlaybackSource? rejectedSource,
    SourceSwitchIssue? sourceIssue,
    String? sourceFailureCode,
    bool clearSourceTransition = false,
    bool? recovering,
  }) => PlaybackView(
    phase: phase ?? this.phase,
    request: request,
    snapshot: snapshot ?? this.snapshot,
    volume: volume ?? this.volume,
    error: error,
    qualities: qualities ?? this.qualities,
    quality: quality ?? this.quality,
    switchingQuality: switchingQuality ?? this.switchingQuality,
    qualitySwitchFailed: qualitySwitchFailed ?? this.qualitySwitchFailed,
    pendingQuality: switchingQuality == false
        ? null
        : pendingQuality ?? this.pendingQuality,
    rejectedQuality: qualitySwitchFailed == false
        ? null
        : rejectedQuality ?? this.rejectedQuality,
    sourceMode: sourceMode ?? this.sourceMode,
    pendingSource: clearSourceTransition
        ? null
        : pendingSource ?? this.pendingSource,
    rejectedSource: clearSourceTransition
        ? null
        : rejectedSource ?? this.rejectedSource,
    sourceIssue: clearSourceTransition ? null : sourceIssue ?? this.sourceIssue,
    sourceFailureCode: clearSourceTransition
        ? null
        : sourceFailureCode ?? this.sourceFailureCode,
    recovering: recovering ?? this.recovering,
  );
}
