import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import '../../../core/diagnostics/debug_diagnostics.dart';
import '../../media_extraction/domain/extracted_media.dart';
import '../domain/playback_backend.dart';
import 'mpv_diagnostics.dart';
import 'local_playback_http_session.dart';
import 'playback_http_session.dart';

/// Native playback. The application extractor supplies the relayed renditions.
class MediaKitPlayback implements VideoRenderingBackend {
  final Player _player;
  final _updates = StreamController<PlaybackSnapshot>.broadcast();
  final _errors = StreamController<PlaybackFailure>.broadcast();
  PlaybackHttpSession? _session;
  LocalPlaybackHttpSession? _localSession, _localAudioSession;
  bool _silentVideo = false;
  PlaybackHttpSession? _audioSession;
  VideoController? videoController;
  bool _videoSuppressed = false;
  final _subscriptions = <StreamSubscription<dynamic>>[];

  factory MediaKitPlayback() {
    MediaKit.ensureInitialized();
    return MediaKitPlayback._(
      Player(
        configuration: const PlayerConfiguration(
          vo: 'null',
          protocolWhitelist: ['http', 'tcp', 'crypto'],
          logLevel: kDebugMode ? MPVLogLevel.debug : MPVLogLevel.error,
        ),
      ),
    );
  }

  MediaKitPlayback._(this._player) {
    for (final stream in <Stream<dynamic>>[
      _player.stream.playing,
      _player.stream.position,
      _player.stream.duration,
      _player.stream.buffer,
      _player.stream.buffering,
      _player.stream.completed,
      _player.stream.audioParams,
      _player.stream.videoParams,
    ]) {
      _subscriptions.add(
        stream.listen(
          (_) => _updates.add(snapshot),
          onError: (Object error, StackTrace stack) {
            debugDiagnosticError(
              'player.state_stream',
              error,
              stack,
              category: 'player_error',
            );
            _errors.add(PlaybackFailure.playerError);
          },
        ),
      );
    }
    if (kDebugMode) {
      _subscriptions.add(
        _player.stream.log.listen(
          (log) => logMpvMessage(log.prefix, log.level, log.text),
        ),
      );
    }
    // Observe initialization errors immediately, including release builds:
    // a staged player may initialize long before open() or dispose() awaits
    // the same future. Those operations still see the original failure.
    final native = _player.platform;
    if (native is NativePlayer) {
      unawaited(
        native.future?.then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) {
            debugDiagnosticError(
              'player.native_initialize',
              error,
              stack,
              category: 'player_initialization_error',
            );
          },
        ),
      );
    }
    _subscriptions.add(
      _player.stream.error.listen((message) {
        if (kDebugMode) logMpvMessage('cplayer', 'event', message);
        _errors.add(
          _session?.upstreamAccessDenied == true ||
                  _audioSession?.upstreamAccessDenied == true
              ? PlaybackFailure.accessDenied
              : _session?.initialFormatForbidden == true ||
                  _audioSession?.initialFormatForbidden == true
              ? PlaybackFailure.initialFormatForbidden
              : _audioSession == null && _session?.takeTransientUpstream() == true
                  ? PlaybackFailure.transientUpstream
                  : PlaybackFailure.playerError,
        );
      }),
    );
  }

  @override
  PlaybackSnapshot get snapshot {
    final s = _player.state;
    return PlaybackSnapshot(
      position: s.position,
      duration: s.duration,
      buffered: s.buffer,
      playing: s.playing,
      buffering: s.buffering,
      ready: videoController == null || _videoSuppressed
          ? (s.audioParams.sampleRate ?? 0) > 0 || s.position > Duration.zero
          : (s.videoParams.w ?? 0) > 0 &&
                (s.videoParams.h ?? 0) > 0 &&
                (_silentVideo || (s.audioParams.sampleRate ?? 0) > 0),
      completed: s.completed,
    );
  }

  @override
  Stream<PlaybackSnapshot> get updates => _updates.stream;
  @override
  Stream<PlaybackFailure> get errors => _errors.stream;

  @override
  Future<void> open(MediaFormat format, {double volume = 100}) =>
      _open(format, volume: volume);

  @override
  Future<void> openVideo(
    MediaFormat video, {
    MediaFormat? audio,
    required double volume,
  }) => _open(video, volume: volume, video: true, audio: audio);

  Future<void> _open(
    MediaFormat format, {
    required double volume,
    bool video = false,
    MediaFormat? audio,
  }) async {
    final native = _player.platform;
    if (native is! NativePlayer) {
      debugDiagnostic(
        'player.initialize',
        () =>
            'failure=player_initialization_error native audio backend required',
      );
      throw StateError('Native audio backend required');
    }
    final hadExternalAudio = _audioSession != null || _localAudioSession != null;
    _silentVideo = video && format.kind == MediaFormatKind.video && audio == null;
    await _closeSessions();
    try {
      await native.future;
      await native.setProperty('ytdl', 'no');
      if (hadExternalAudio) {
        await native.setProperty('audio-files', '');
      }
      if (video) {
        final controller = videoController ??= VideoController(_player);
        WidgetsBinding.instance.ensureVisualUpdate();
        await controller.platform.future;
      } else {
        await native.setProperty('vid', 'no');
      }
      await native.setProperty('cache-on-disk', 'no');
      await _player.setVolume(volume);
    } catch (error, stack) {
      debugDiagnosticError(
        'player.initialize',
        error,
        stack,
        category: 'player_initialization_error',
      );
      rethrow;
    }
    try {
      if (format.appOwnedFile case final file?) {
        final session = _localSession = await LocalPlaybackHttpSession.start(file);
        if (audio != null) {
          final audioFile = audio.appOwnedFile;
          if (audioFile == null) throw StateError('Local audio required');
          final companion = _localAudioSession =
              await LocalPlaybackHttpSession.start(audioFile);
          await native.command([
            'change-list', 'audio-files', 'append', companion.playerUrl.toString(),
          ]);
        }
        await _player.open(Media(session.playerUrl.toString()), play: true);
        return;
      }
      final session = _session = await PlaybackHttpSession.start(format);
      if (audio != null) {
        final audioSession = _audioSession = await PlaybackHttpSession.start(
          audio,
        );
        // Append a single path. Assigning the path list directly would parse
        // URL colons as separators on Unix.
        await native.command([
          'change-list',
          'audio-files',
          'append',
          audioSession.playerUrl.toString(),
        ]);
      }
      await _player.open(Media(session.playerUrl.toString()), play: true);
    } catch (error, stack) {
      debugDiagnosticError(
        'player.open',
        error,
        stack,
        category: 'player_open_error',
      );
      await _closeSessions();
      throw const PlaybackHttpException();
    }
  }

  @override
  Future<void> setVideoRendering(bool visible) async {
    // A silent video needs its only playback track even when its surface
    // is hidden. Disabling it would leave mpv with no playable tracks.
    if (_silentVideo || videoController == null || _videoSuppressed == !visible) return;
    final native = _player.platform;
    if (native is! NativePlayer) return;
    // mpv's video track selection does not change the audio track, relay,
    // pause flag or timeline. Restore automatic video track selection only.
    await native.setProperty('vid', visible ? 'auto' : 'no');
    _videoSuppressed = !visible;
  }

  @override
  Future<void> play() => _player.play();
  @override
  Future<void> pause() => _player.pause();
  @override
  Future<void> seek(Duration position) => _player.seek(position);
  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);
  @override
  Future<void> dispose() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    try {
      await _closeSessions();
    } finally {
      try {
        final native = _player.platform;
        try {
          if (native is NativePlayer) await native.future;
        } finally {
          await _player.dispose();
        }
      } finally {
        await _updates.close();
        await _errors.close();
      }
    }
  }

  Future<void> _closeSessions() async {
    final session = _session;
    final audio = _audioSession;
    final local = _localSession;
    final localAudio = _localAudioSession;
    _localAudioSession = null;
    _localSession = null;
    _session = null;
    _audioSession = null;
    await Future.wait([
      if (session != null) session.close(),
      if (audio != null) audio.close(),
      if (local != null) local.close(),
      if (localAudio != null) localAudio.close(),
    ]);
  }
}
