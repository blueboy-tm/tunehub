import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';

import 'playback_error_labels.dart';
import '../../library/domain/local_track_reference.dart';
import '../application/playback_controller.dart';
import '../domain/playback_backend.dart';

String playbackProvider(BuildContext context, PlaybackRequest request) {
  if (request.source.provider == localTrackProvider) {
    return AppLocalizations.of(context)!.localAudioSource;
  }
  final provider = providerNames[request.source.provider] ?? request.source.provider;
  return request.possible
      ? AppLocalizations.of(context)!.unverifiedPlaybackProvider(provider)
      : provider;
}

String? playbackStatus(BuildContext context, PlaybackView view, {bool showBuffering = true}) =>
    view.recovering ? AppLocalizations.of(context)!.sourceRecovering :
    view.switchingSource ? AppLocalizations.of(context)!.sourceSwitching :
    switch (view.phase) {
      PlaybackPhase.extracting => AppLocalizations.of(context)!.resolvingAudio,
      PlaybackPhase.opening => AppLocalizations.of(context)!.openingStream,
      PlaybackPhase.completed => AppLocalizations.of(context)!.finished,
      PlaybackPhase.failed =>
        view.error == 'playback_failed'
            ? AppLocalizations.of(context)!.playbackFailed
            : extractionErrorLabel(AppLocalizations.of(context)!, view.error ?? 'unknown'),
      PlaybackPhase.active when showBuffering && view.snapshot.buffering => AppLocalizations.of(context)!.buffering,
      _ => null,
    };

String playbackQualityLabel(BuildContext context, PlaybackQuality quality) {
  final parts = [
    if (quality.height case final height?) '${height}p',
    ?quality.codec,
    if (quality.bitrate case final bitrate?) '${bitrate.round()} kbps',
  ];
  final l = AppLocalizations.of(context)!;
  if (parts.isEmpty) parts.add(quality.hls ? l.qualityUnknown : l.audioStream);
  if (quality.hls) parts.insert(0, 'HLS');
  if (quality.renditionId case final id? when quality.hls || quality.distinguishRendition) {
    parts.add(l.qualityRendition(id.startsWith('direct:') ? id.substring(7) : id));
  }
  return parts.join(' · ');
}

String playbackTime(Duration value) {
  String pad(int part) => part.toString().padLeft(2, '0');
  final seconds = pad(value.inSeconds % 60);
  if (value.inHours == 0) return '${value.inMinutes}:$seconds';
  return '${value.inHours}:${pad(value.inMinutes % 60)}:$seconds';
}

bool canToggleTransport(PlaybackView view) => switch (view.phase) {
  PlaybackPhase.completed => true,
  PlaybackPhase.active => view.snapshot.playing ||
      !(view.switchingSource || view.switchingQuality || view.recovering),
  _ => false,
};

class PlaybackTransport extends StatelessWidget {
  const PlaybackTransport({
    super.key,
    required this.view,
    required this.controller,
    this.large = false,
    this.showStop = true,
  });

  final bool large, showStop;
  final PlaybackView view;
  final PlaybackController controller;

  @override
  Widget build(BuildContext context) {
    final failed = view.phase == PlaybackPhase.failed;
    final finished = view.phase == PlaybackPhase.completed;
    final playing = view.snapshot.playing;
    final (icon, label) = switch ((failed, finished, playing)) {
      (true, _, _) => (AppIcons.arrowClockwise, AppLocalizations.of(context)!.retry),
      (_, true, _) => (AppIcons.arrowCounterClockwise, AppLocalizations.of(context)!.replay),
      (_, _, true) => (AppIcons.pause, AppLocalizations.of(context)!.pause),
      _ => (AppIcons.play, AppLocalizations.of(context)!.play),
    };
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    // Use the same Wave action color as the app's filled buttons. The
    // white foreground remains explicit rather than inheriting icon tints.
    final filledStyle = theme.filledButtonTheme.style;
    final fill = filledStyle?.backgroundColor?.resolve({}) ?? colors.primary;
    final foreground = filledStyle?.foregroundColor?.resolve({}) ?? colors.onPrimary;
    final playSize = large ? 72.0 : 48.0;
    final stopSize = large ? 56.0 : 48.0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton.filled(
          key: const Key('playback-toggle'),
          icon: Icon(icon),
          iconSize: large ? 32 : 24,
          style: IconButton.styleFrom(
            backgroundColor: fill,
            foregroundColor: foreground,
            minimumSize: Size.square(playSize),
            fixedSize: Size.square(playSize),
            shape: const CircleBorder(),
          ),
          tooltip: label,
          onPressed: failed ? controller.retry
              : canToggleTransport(view) ? controller.toggle : null,
        ),
        if (showStop) ...[
          SizedBox(width: large ? BrandSpace.lg : BrandSpace.sm),
          IconButton.outlined(
            key: const Key('playback-stop'),
            icon: const Icon(AppIcons.stop),
            iconSize: large ? 24 : 22,
            style: IconButton.styleFrom(
              foregroundColor: colors.primary,
              backgroundColor: colors.surfaceContainerHighest,
              side: BorderSide(color: colors.outline),
              minimumSize: Size.square(stopSize),
              fixedSize: Size.square(stopSize),
              shape: const CircleBorder(),
            ),
            tooltip: AppLocalizations.of(context)!.stop,
            onPressed: controller.stop,
          ),
        ],
      ],
    );
  }
}

class PlaybackProgress extends StatefulWidget {
  const PlaybackProgress({
    super.key,
    required this.snapshot,
    required this.enabled,
    required this.onSeek,
  });

  final PlaybackSnapshot snapshot;
  final bool enabled;
  final Future<void> Function(Duration) onSeek;

  @override
  State<PlaybackProgress> createState() => _PlaybackProgressState();
}

class _PlaybackProgressState extends State<PlaybackProgress> {
  double? _drag;

  @override
  void didUpdateWidget(PlaybackProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled || widget.snapshot.duration <= Duration.zero) _drag = null;
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = widget.snapshot;
    final duration = snapshot.duration.inMilliseconds;
    final canSeek = widget.enabled && duration > 0;
    final max = duration > 0 ? duration.toDouble() : 1.0;
    final position = duration > 0
        ? Duration(
            milliseconds: (_drag ?? snapshot.position.inMilliseconds)
                .clamp(0, duration)
                .round(),
          )
        : snapshot.position;
    final buffered = snapshot.buffered.inMilliseconds;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Row(
      children: [
        Text(playbackTime(position), style: _timeStyle(context)),
        Expanded(
          child: Semantics(
            label: AppLocalizations.of(context)!.playbackPosition,
            child: Slider(
              value: duration > 0 ? position.inMilliseconds.toDouble() : 0,
              max: max,
              secondaryTrackValue: duration > 0 && buffered > 0
                  ? buffered.toDouble()
                  : null,
              semanticFormatterCallback: (value) =>
                  playbackTime(Duration(milliseconds: value.round())),
              onChanged: canSeek
                  ? (value) => setState(() => _drag = value)
                  : null,
              onChangeEnd: canSeek
                  ? (value) async {
                      try {
                        await widget.onSeek(
                          Duration(milliseconds: value.round()),
                        );
                      } finally {
                        if (mounted && _drag == value) {
                          setState(() => _drag = null);
                        }
                      }
                    }
                  : null,
            ),
          ),
        ),
        Text(duration > 0 ? playbackTime(snapshot.duration) : '–:––', style: _timeStyle(context)),
      ],
      ),
    );
  }

  TextStyle? _timeStyle(BuildContext context) => Theme.of(context).textTheme.labelMedium?.copyWith(
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}
