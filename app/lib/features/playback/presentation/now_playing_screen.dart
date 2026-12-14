import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../application/playback_controller.dart';
import '../domain/playback_backend.dart';
import 'playback_controls.dart';

class NowPlayingScreen extends ConsumerWidget {
  const NowPlayingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(playbackControllerProvider);
    final controller = ref.read(playbackControllerProvider.notifier);
    final request = view.request;
    final video = ref.watch(playbackVideoControllerProvider);
    final artwork = request == null ? null : ref.watch(artworkAccessProvider);
    final theme = Theme.of(context);
    final status = playbackStatus(context, view);
    final volumeLabel = tr(context, 'Volume', 'صدا');
    return Scaffold(
      appBar: AppBar(title: Text(tr(context, 'Now Playing', 'در حال پخش'))),
      body: SafeArea(
        child: request == null
            ? Center(
                child: Text(
                  tr(context, 'Nothing playing', 'قطعه‌ای در حال پخش نیست'),
                ),
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  final artworkSize = (constraints.maxWidth - 48).clamp(
                    1.0,
                    320.0,
                  );
                  return SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 16,
                    ),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 480),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (video != null)
                              AspectRatio(
                                aspectRatio: 16 / 9,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    Video(
                                      key: ObjectKey(video),
                                      controller: video,
                                      controls: NoVideoControls,
                                      wakelock: false,
                                    ),
                                    ValueListenableBuilder(
                                      valueListenable: video.rect,
                                      builder: (context, rect, _) =>
                                          rect == null || rect.width <= 1
                                          ? const Center(
                                              child:
                                                  CircularProgressIndicator(),
                                            )
                                          : const SizedBox.shrink(),
                                    ),
                                  ],
                                ),
                              )
                            else
                              Center(
                                child: Artwork(
                                  key: ObjectKey(request),
                                  access: artwork!,
                                  item: request.item,
                                  size: artworkSize,
                                  presentation: ArtworkContext.detail,
                                ),
                              ),
                            const SizedBox(height: 20),
                            Text(
                              request.item.name,
                              style: theme.textTheme.titleLarge,
                            ),
                            if (request.item.artists.isNotEmpty)
                              Text(request.item.artists.join(', ')),
                            Text(
                              playbackProvider(context, request),
                              style: theme.textTheme.labelLarge,
                            ),
                            const SizedBox(height: 12),
                            if (status != null)
                              Text(status, style: theme.textTheme.bodySmall),
                            if (view.switchingQuality)
                              Text(
                                tr(
                                  context,
                                  'Switching quality…',
                                  'در حال تغییر کیفیت…',
                                ),
                              ),
                            if (view.qualitySwitchFailed)
                              Text(
                                tr(
                                  context,
                                  'Could not switch quality.',
                                  'تغییر کیفیت ممکن نبود.',
                                ),
                              ),
                            if (view.loading ||
                                view.snapshot.buffering ||
                                view.switchingQuality)
                              const LinearProgressIndicator(),
                            PlaybackProgress(
                              key: ObjectKey(request),
                              snapshot: view.snapshot,
                              enabled: view.canSeek,
                              onSeek: controller.seek,
                            ),
                            Center(
                              child: PlaybackTransport(
                                view: view,
                                controller: controller,
                              ),
                            ),
                            if (view.quality != null)
                              _QualityControls(
                                view: view,
                                controller: controller,
                              ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Text(volumeLabel),
                                Expanded(
                                  child: Semantics(
                                    label: volumeLabel,
                                    child: Slider(
                                      value: view.volume,
                                      max: 100,
                                      divisions: 100,
                                      semanticFormatterCallback: (value) =>
                                          '${value.round()}%',
                                      onChanged: controller.setVolume,
                                    ),
                                  ),
                                ),
                                Text('${view.volume.round()}%'),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }
}

class _QualityControls extends StatelessWidget {
  const _QualityControls({required this.view, required this.controller});

  final PlaybackView view;
  final PlaybackController controller;

  @override
  Widget build(BuildContext context) {
    final current = view.quality!;
    final audio = view.qualities.where(
      (quality) => quality.mode == PlaybackMode.audio,
    );
    final video = view.qualities.where(
      (quality) => quality.mode == PlaybackMode.video,
    );
    final options = current.mode == PlaybackMode.audio ? audio : video;
    final canSwitch =
        view.phase == PlaybackPhase.active && !view.switchingQuality;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (video.isNotEmpty)
          SegmentedButton<PlaybackMode>(
            segments: [
              ButtonSegment(
                value: PlaybackMode.audio,
                label: Text(tr(context, 'Audio', 'صدا')),
                icon: const Icon(Icons.headphones),
              ),
              ButtonSegment(
                value: PlaybackMode.video,
                label: Text(tr(context, 'Video', 'ویدیو')),
                icon: const Icon(Icons.videocam_outlined),
              ),
            ],
            selected: {current.mode},
            onSelectionChanged: canSwitch
                ? (modes) {
                    final next = modes.single == PlaybackMode.audio
                        ? audio.first
                        : video.first;
                    if (next.mode != current.mode) {
                      controller.switchQuality(next);
                    }
                  }
                : null,
          ),
        Row(
          children: [
            Text(tr(context, 'Quality', 'کیفیت')),
            const SizedBox(width: 12),
            Expanded(
              child: DropdownButton<PlaybackQuality>(
                isExpanded: true,
                value: current,
                items: [
                  for (final quality in options)
                    DropdownMenuItem(
                      value: quality,
                      child: Text(
                        _label(context, quality),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: canSwitch && options.length > 1
                    ? (quality) {
                        if (quality != null) controller.switchQuality(quality);
                      }
                    : null,
              ),
            ),
          ],
        ),
      ],
    );
  }

  String _label(BuildContext context, PlaybackQuality quality) {
    final parts = [
      if (quality.height case final height?) '${height}p',
      ?quality.codec,
      if (quality.bitrate case final bitrate?) '${bitrate.round()} kbps',
    ];
    return parts.isEmpty
        ? tr(context, 'Audio stream', 'جریان صوتی')
        : parts.join(' · ');
  }
}
