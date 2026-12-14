import 'package:flutter/material.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';

import '../../media_extraction/application/media_extractor.dart';
import '../application/playback_controller.dart';
import '../domain/playback_backend.dart';

String playbackProvider(BuildContext context, PlaybackRequest request) => [
  providerNames[request.source.provider] ?? request.source.provider,
  if (request.possible) tr(context, 'Unverified source', 'منبع تأییدنشده'),
].join(' · ');

String? playbackStatus(BuildContext context, PlaybackView view) =>
    switch (view.phase) {
      PlaybackPhase.extracting => tr(
        context,
        'Resolving audio…',
        'در حال استخراج صدا…',
      ),
      PlaybackPhase.opening => tr(
        context,
        'Opening stream…',
        'در حال باز کردن جریان…',
      ),
      PlaybackPhase.completed => tr(context, 'Finished', 'پخش پایان یافت'),
      PlaybackPhase.failed =>
        view.error == 'playback_failed'
            ? tr(
                context,
                'Could not play this stream.',
                'پخش این جریان ممکن نبود.',
              )
            : ExtractionException(view.error ?? 'unknown').message,
      PlaybackPhase.active when view.snapshot.buffering => tr(
        context,
        'Buffering…',
        'در حال بافر…',
      ),
      _ => null,
    };

class PlaybackTransport extends StatelessWidget {
  const PlaybackTransport({
    super.key,
    required this.view,
    required this.controller,
  });

  final PlaybackView view;
  final PlaybackController controller;

  @override
  Widget build(BuildContext context) {
    final failed = view.phase == PlaybackPhase.failed;
    final finished = view.phase == PlaybackPhase.completed;
    final playing = view.snapshot.playing;
    final (icon, label) = switch ((failed, finished, playing)) {
      (true, _, _) => (Icons.refresh, tr(context, 'Retry', 'تلاش دوباره')),
      (_, true, _) => (Icons.replay, tr(context, 'Replay', 'پخش دوباره')),
      (_, _, true) => (Icons.pause, tr(context, 'Pause', 'مکث')),
      _ => (Icons.play_arrow, tr(context, 'Play', 'پخش')),
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          icon: Icon(icon),
          tooltip: label,
          onPressed: view.loading || view.switchingQuality
              ? null
              : (failed ? controller.retry : controller.toggle),
        ),
        IconButton(
          icon: const Icon(Icons.stop),
          tooltip: tr(context, 'Stop', 'توقف'),
          onPressed: controller.stop,
        ),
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

  String _time(Duration value) {
    String pad(int part) => part.toString().padLeft(2, '0');
    final seconds = pad(value.inSeconds % 60);
    if (value.inHours == 0) return '${value.inMinutes}:$seconds';
    return '${value.inHours}:${pad(value.inMinutes % 60)}:$seconds';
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
    return Row(
      children: [
        Text(_time(position)),
        Expanded(
          child: Semantics(
            label: tr(context, 'Playback position', 'موقعیت پخش'),
            child: Slider(
              value: duration > 0 ? position.inMilliseconds.toDouble() : 0,
              max: max,
              secondaryTrackValue: duration > 0 && buffered > 0
                  ? buffered.toDouble()
                  : null,
              semanticFormatterCallback: (value) =>
                  _time(Duration(milliseconds: value.round())),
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
        Text(duration > 0 ? _time(snapshot.duration) : '–:––'),
      ],
    );
  }
}
