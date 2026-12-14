import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/diagnostics/debug_diagnostics.dart';
import '../domain/playback_backend.dart';

/// Optional on desktop and in pure controller tests. One app-lifetime handler,
/// one PlaybackController and one existing media_kit player.
final backgroundPlaybackProvider = Provider<BackgroundPlayback?>((ref) => null);

class BackgroundPlayback extends BaseAudioHandler {
  BackgroundPlayback({
    required Future<bool> Function() activateSession,
    required Future<void> Function() deactivateSession,
  }) : _activateSession = activateSession,
       _deactivateSession = deactivateSession;

  final Future<bool> Function() _activateSession;
  final Future<void> Function() _deactivateSession;
  bool _sessionActive = false;
  Future<void> Function()? _play, _pause, _stop;
  Future<void> Function(Duration)? _seek;
  PlaybackRequest? _request;
  int _mediaId = 0;
  bool _canSeek = false;
  bool _switching = false;

  static Future<BackgroundPlayback> initialize() async {
    final session = await AudioSession.instance;
    await session.configure(
      const AudioSessionConfiguration.music().copyWith(
        androidWillPauseWhenDucked: true,
      ),
    );
    final handler = BackgroundPlayback(
      activateSession: () => session.setActive(true),
      deactivateSession: () async { await session.setActive(false); },
    );
    await AudioService.init(
      builder: () => handler,
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'dev.tunehub.app.playback',
        androidNotificationChannelName: 'TuneHub playback',
        // Keep the existing media notification available for background
        // resume. Stop/finish/failure publish idle, removing the service.
        androidStopForegroundOnPause: false,
        androidResumeOnClick: false,
      ),
    );
    // App-lifetime subscriptions. No automatic resume after an interruption:
    // it could conflict with a later user pause or source-policy change.
    session.interruptionEventStream.listen((event) {
      if (event.begin) unawaited(handler.pause());
    });
    session.becomingNoisyEventStream.listen((_) {
      unawaited(handler.pause());
    });
    return handler;
  }

  void bind({
    required Future<void> Function() play,
    required Future<void> Function() pause,
    required Future<void> Function() stop,
    required Future<void> Function(Duration) seek,
  }) {
    _play = play;
    _pause = pause;
    _stop = stop;
    _seek = seek;
  }

  void unbind() {
    _play = null;
    _pause = null;
    _stop = null;
    _seek = null;
    publish(const PlaybackView());
  }

  Future<bool> activate() async {
    if (_sessionActive) return true;
    try {
      return _sessionActive = await _activateSession();
    } catch (error, stack) {
      debugDiagnosticError('playback.audio_focus', error, stack,
          category: 'player_control_error');
      return false;
    }
  }

  Future<void> deactivate() async {
    if (!_sessionActive) return;
    _sessionActive = false;
    try {
      await _deactivateSession();
    } catch (error, stack) {
      debugDiagnosticError('playback.audio_focus_release', error, stack,
          category: 'player_control_error');
    }
  }

  @override
  Future<void> play() async { await _play?.call(); }

  @override
  Future<void> pause() async { await _pause?.call(); }

  @override
  Future<void> stop() async { await _stop?.call(); }

  @override
  Future<void> seek(Duration position) async { await _seek?.call(position); }

  @override
  Future<void> onTaskRemoved() async {
    // Keep the running song on Android task removal. A paused session
    // need not hold a foreground service after the UI has gone away.
    if (!playbackState.value.playing) await stop();
  }

  /// Publish display metadata only: no stream URL, headers, cookies or relay
  /// token, and no network artwork fetch from a system media callback.
  void publish(PlaybackView view) {
    final request = view.request;
    final terminal = request == null ||
        view.phase == PlaybackPhase.idle ||
        view.phase == PlaybackPhase.failed ||
        view.phase == PlaybackPhase.completed;
    if (terminal || request == null) {
      _request = null;
      _canSeek = false;
      _switching = false;
      if (playbackState.value.processingState != AudioProcessingState.idle) {
        playbackState.add(PlaybackState());
      }
      if (mediaItem.value != null) mediaItem.add(null);
      return;
    }
    final snapshot = view.snapshot;
    final changedTrack = !identical(_request, request);
    if (changedTrack) {
      _request = request;
      _mediaId++;
    }
    final duration = snapshot.duration > Duration.zero ? snapshot.duration : null;
    if (changedTrack || mediaItem.value?.duration != duration) {
      mediaItem.add(MediaItem(
        id: 'tunehub-session-$_mediaId',
        title: request.item.name,
        artist: request.item.artists.join(', '),
        duration: duration,
      ));
    }
    final processing = view.loading
        ? AudioProcessingState.loading
        : snapshot.buffering
        ? AudioProcessingState.buffering
        : AudioProcessingState.ready;
    final previous = playbackState.value;
    final controlsChanged = _canSeek != view.canSeek || _switching != view.switchingQuality;
    _canSeek = view.canSeek;
    _switching = view.switchingQuality;
    // A native player's position events can arrive many times per second.
    // Do not send each one across the system media-session platform channel.
    if (!changedTrack && !controlsChanged &&
        previous.processingState == processing &&
        previous.playing == snapshot.playing &&
        previous.updatePosition.inSeconds == snapshot.position.inSeconds &&
        previous.bufferedPosition.inSeconds == snapshot.buffered.inSeconds &&
        (snapshot.playing || previous.updatePosition == snapshot.position)) {
      return;
    }
    playbackState.add(PlaybackState(
      processingState: processing,
      playing: snapshot.playing,
      controls: [
        if (!view.loading && !view.switchingQuality)
          snapshot.playing ? MediaControl.pause : MediaControl.play,
        MediaControl.stop,
      ],
      systemActions: {if (view.canSeek) MediaAction.seek},
      updatePosition: snapshot.position,
      bufferedPosition: snapshot.buffered,
    ));
  }
}
