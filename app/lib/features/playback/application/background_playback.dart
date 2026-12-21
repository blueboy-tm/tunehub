import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Color;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../../core/diagnostics/debug_diagnostics.dart';
import '../../artwork/application/artwork_access.dart';
import '../../library/application/local_track_provider.dart';
import '../../library/domain/local_track_reference.dart';
import 'background_artwork.dart';
import '../domain/playback_backend.dart';

/// Optional on desktop and in pure controller tests. One app-lifetime handler,
/// one PlaybackController and one existing media_kit player.
final backgroundPlaybackProvider = Provider<BackgroundPlayback?>((ref) => null);

class BackgroundPlayback extends BaseAudioHandler {
  BackgroundPlayback({
    required Future<bool> Function() activateSession,
    required Future<void> Function() deactivateSession,
    this.resolveArtwork,
    this.keepAndroidPlaybackStarting = false,
  }) : _activateSession = activateSession,
       _deactivateSession = deactivateSession;

  final Future<bool> Function() _activateSession;
  final Future<void> Function() _deactivateSession;
  final ResolveBackgroundArtwork? resolveArtwork;
  final bool keepAndroidPlaybackStarting;
  int _artworkGeneration = 0;
  Uri? _artUri;
  MusicItem? _artworkItem;
  String? _artworkKey;
  bool _sessionActive = false;
  Future<void> Function()? _play, _pause, _stop;
  Future<void> Function(Duration)? _seek;
  PlaybackRequest? _request;
  int _mediaId = 0;
  bool _canSeek = false;
  bool _switching = false;

  static Future<BackgroundPlayback> initialize({required ArtworkAccess artwork}) async {
    final session = await AudioSession.instance;
    await session.configure(
      const AudioSessionConfiguration.music().copyWith(
        androidWillPauseWhenDucked: true,
      ),
    );
    final handler = BackgroundPlayback(
      activateSession: () => session.setActive(true),
      deactivateSession: () async { await session.setActive(false); },
      resolveArtwork: (request, current) async {
        if (request.source.provider != localTrackProvider) {
          return loadBackgroundArtwork(artwork, request, current);
        }
        final store = await appLocalTrackStore();
        final file = await store.artworkFor(request.source.url);
        return current() ? file?.uri : null;
      },
      keepAndroidPlaybackStarting: defaultTargetPlatform == TargetPlatform.android,
    );
    // audio_service reports native publication failures asynchronously, not
    // through initialize(). Keep a sanitized marker in Android Release logs.
    if (defaultTargetPlatform == TargetPlatform.android) {
      AudioService.asyncError.listen((error) {
        debugPrint('[TuneHubMedia] publication_failed ${androidMediaFailureKind(error)}');
      });
    }
    await AudioService.init(
      builder: () => handler,
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'dev.tunehub.app.playback',
        androidNotificationChannelName: 'TuneHub playback',
        androidNotificationIcon: 'drawable/ic_playback_notification',
        notificationColor: Color(0xff7336db),
        // Keep the existing media notification available for background
        // resume. Stop/finish/failure publish idle, removing the service.
        androidStopForegroundOnPause: false,
        androidResumeOnClick: false,
        artDownscaleWidth: 512,
        artDownscaleHeight: 512,
      ),
    );
    if (defaultTargetPlatform == TargetPlatform.android) {
      debugPrint('[TuneHubMedia] initialized');
    }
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

  /// Publish only display metadata and a validated local artwork file.
  /// System callbacks never receive provider URLs, headers or relay tokens.
  void _publishItem(PlaybackRequest request, Duration? duration) {
    mediaItem.add(MediaItem(
      id: 'tunehub-session-$_mediaId',
      title: request.item.name,
      artist: request.item.artists.join(', '),
      duration: duration,
      artUri: _artUri,
    ));
  }

  void _loadArtwork(PlaybackRequest request) {
    final resolve = resolveArtwork;
    if (resolve == null) return;
    final generation = _artworkGeneration;
    bool current() => generation == _artworkGeneration &&
        identical(_request, request);
    unawaited(() async {
      try {
        final artworkItem = _artworkItem;
        final input = artworkItem == null || identical(artworkItem, request.item)
            ? request
            : PlaybackRequest(artworkItem, request.source, possible: request.possible);
        final uri = await resolve(input, current);
        if (!current() || uri == null || uri.scheme != 'file' || uri == _artUri) return;
        _artUri = uri;
        _publishItem(request, mediaItem.value?.duration);
      } catch (_) {
        // Missing artwork must never fail or delay playback. Do not log URLs.
      }
    }());
  }

  static String _keyForArtwork(MusicItem item) =>
      jsonEncode([item.links, item.source['artwork']]);

  /// Apply late discovery art to the same media item without changing its
  /// playback request, native media ID or duration. Keep valid existing art
  /// while a new local file is being loaded.
  void updateDiscoveredArtwork(PlaybackRequest request, MusicItem item) {
    if (resolveArtwork == null || !identical(_request, request) || request.possible ||
        item.kind != MusicKind.track || item.source['candidate'] == true ||
        (item.matchStatus?.startsWith('possible') ?? false) ||
        item.links[request.source.provider] != request.source.url ||
        item.source['artwork'] is! Map ||
        !(item.source['artwork'] as Map).values.any((rows) => artworkList(rows).isNotEmpty)) {
      return;
    }
    final key = _keyForArtwork(item);
    if (key == _artworkKey) return;
    _artworkItem = item;
    _artworkKey = key;
    _artworkGeneration++;
    _loadArtwork(request);
  }

  // A provider-policy change invalidates any previously admitted artwork.
  void refreshArtwork() {
    final request = _request;
    if (request == null) return;
    _artworkGeneration++;
    _artUri = null;
    _publishItem(request, mediaItem.value?.duration);
    _loadArtwork(request);
  }

  void publish(PlaybackView view) {
    final request = view.request;
    if (request == null ||
        view.phase == PlaybackPhase.idle ||
        view.phase == PlaybackPhase.failed ||
        view.phase == PlaybackPhase.completed) {
      if (_request != null) _artworkGeneration++;
      _request = null;
      _artworkItem = null;
      _artworkKey = null;
      _artUri = null;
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
      _artworkItem = request.item;
      _artworkKey = resolveArtwork == null ? null : _keyForArtwork(request.item);
      _mediaId++;
      _artUri = null;
      _artworkGeneration++;
    }
    final duration = snapshot.duration > Duration.zero ? snapshot.duration : null;
    if (changedTrack || mediaItem.value?.duration != duration) {
      _publishItem(request, duration);
    }
    if (changedTrack) _loadArtwork(request);
    final processing = view.loading
        ? AudioProcessingState.loading
        : snapshot.buffering
        ? AudioProcessingState.buffering
        : AudioProcessingState.ready;
    // Android starts the foreground service on play intent. Publish that
    // intent while resolving or opening, before the activity can go away.
    final playing = snapshot.playing || (keepAndroidPlaybackStarting && view.loading);
    final previous = playbackState.value;
    final switching = view.switchingQuality || view.switchingSource || view.recovering;
    final controlsChanged = _canSeek != view.canSeek || _switching != switching;
    _canSeek = view.canSeek;
    _switching = switching;
    // A native player's position events can arrive many times per second.
    // Do not send each one across the system media-session platform channel.
    if (!changedTrack && !controlsChanged &&
        previous.processingState == processing &&
        previous.playing == playing &&
        previous.updatePosition.inSeconds == snapshot.position.inSeconds &&
        previous.bufferedPosition.inSeconds == snapshot.buffered.inSeconds &&
        (playing || previous.updatePosition == snapshot.position)) {
      return;
    }
    if (keepAndroidPlaybackStarting &&
        (previous.processingState != processing || previous.playing != playing)) {
      debugPrint('[TuneHubMedia] state=${processing.name} playing=$playing');
    }
    playbackState.add(PlaybackState(
      processingState: processing,
      playing: playing,
      controls: [
        if ((!view.loading || playing) && !view.switchingQuality)
          playing ? MediaControl.pause : MediaControl.play,
        MediaControl.stop,
      ],
      speed: view.loading ? 0.0 : 1.0,
      systemActions: {if (view.canSeek) MediaAction.seek},
      updatePosition: snapshot.position,
      bufferedPosition: snapshot.buffered,
    ));
  }
}

/// Classify native errors without printing exception messages, identifiers,
/// URLs, stack traces, media metadata or credentials in Release logs.
String androidMediaFailureKind(Object error) {
  if (error is! PlatformException) return 'unexpected';
  final message = '${error.code} ${error.message ?? ''}'.toLowerCase();
  if (message.contains('icon resource id') ||
      message.contains('invalid notification') ||
      message.contains('bad notification')) {
    return 'notification_resource';
  }
  if (message.contains('foregroundservicestartnotallowed') ||
      message.contains('startforeground') ||
      message.contains('foreground service')) {
    return 'foreground_service';
  }
  if (message.contains('securityexception') ||
      message.contains('permission')) {
    return 'permission';
  }
  return 'platform';
}
