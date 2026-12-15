import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/widgets/brand_assets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../application/playback_controller.dart';
import '../domain/playback_backend.dart';
import 'playback_controls.dart';
import '../application/playback_discovery.dart';
import 'source_discovery_panel.dart';

class NowPlayingScreen extends ConsumerWidget {
  const NowPlayingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(playbackControllerProvider);
    final controller = ref.read(playbackControllerProvider.notifier);
    final request = view.request;
    final discovery = ref.watch(playbackDiscoveryProvider);

    final video = ref.watch(playbackVideoControllerProvider);
    final artwork = request == null ? null : ref.watch(artworkAccessProvider);
    final theme = Theme.of(context);
    final status = playbackStatus(context, view);
    final volumeLabel = AppLocalizations.of(context)!.volume;
    return Scaffold(
      appBar: AppBar(title: Text(AppLocalizations.of(context)!.nowPlaying)),
      body: SafeArea(
        child: request == null
            ? discovery.item == null ? Center(
                child: Text(AppLocalizations.of(context)!.nothingPlaying),
              ) : SingleChildScrollView(padding: const EdgeInsets.all(16),
                child: SourceDiscoveryPanel(discovery: discovery, playback: view,
                    controller: controller))
            : LayoutBuilder(
                builder: (context, constraints) {
                  final displayItem = discovery.matches(request) ? discovery.item! : request.item;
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
                                      controls: (videoState) => _VideoSessionControls(videoState: videoState),
                                      wakelock: false,
                                      pauseUponEnteringBackgroundMode: false,
                                      resumeUponEnteringForegroundMode: false,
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
                                  item: displayItem,
                                  size: artworkSize,
                                  presentation: ArtworkContext.detail,
                                ),
                              ),
                            const SizedBox(height: 20),
                            Text(
                              displayItem.name,
                              style: theme.textTheme.titleLarge,
                            ),
                            if (displayItem.artists.isNotEmpty)
                              Text(displayItem.artists.join(', ')),
                            Wrap(
                              key: const Key('now-playing-current-source'),
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              children: [
                                ProviderMark(provider: request.source.provider),
                                Text(
                                  playbackProvider(context, request),
                                  style: theme.textTheme.labelLarge,
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            if (status != null)
                              Text(status, style: theme.textTheme.bodySmall),
                            if (view.switchingQuality)
                              Text(
                                AppLocalizations.of(context)!.switchingQuality,
                              ),
                            if (view.qualitySwitchFailed)
                              Text(
                                AppLocalizations.of(context)!.couldNotSwitchQuality,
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
                            SourceDiscoveryPanel(
                              discovery: discovery.matches(request) ? discovery :
                                  PlaybackDiscoveryView(item: request.item),
                              playback: view, controller: controller),
                            if (discovery.finding || discovery.exhausted)
                              SourceDiscoveryPanel(discovery: discovery, playback: view,
                                  controller: controller),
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
                                          AppLocalizations.of(context)!.percentage(MaterialLocalizations.of(context).formatDecimal(value.round())),
                                      onChanged: controller.setVolume,
                                    ),
                                  ),
                                ),
                                Text(AppLocalizations.of(context)!.percentage(MaterialLocalizations.of(context).formatDecimal(view.volume.round()))),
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
        view.phase == PlaybackPhase.active && !view.switchingQuality &&
        !view.switchingSource && !view.recovering;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (video.isEmpty)
          Text(AppLocalizations.of(context)!.noCompatibleVideo,
              style: Theme.of(context).textTheme.bodySmall),
        if (video.isNotEmpty)
          SegmentedButton<PlaybackMode>(
            segments: [
              ButtonSegment(
                value: PlaybackMode.audio,
                label: Text(AppLocalizations.of(context)!.audio),
                icon: const Icon(AppIcons.headphones),
              ),
              ButtonSegment(
                value: PlaybackMode.video,
                label: Text(AppLocalizations.of(context)!.video),
                icon: const Icon(AppIcons.videoCamera),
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
            Text(AppLocalizations.of(context)!.quality),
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
        ? AppLocalizations.of(context)!.audioStream
        : parts.join(' · ');
  }
}

/// All fullscreen transport uses the existing application session, not the
/// plugin's direct Player controls. The plugin owns fullscreen navigation
/// and restoration; no additional VideoController or Player is created.
class _VideoSessionControls extends ConsumerWidget {
  const _VideoSessionControls({required this.videoState});
  final VideoState videoState;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final view = ref.watch(playbackControllerProvider);
    final controller = ref.read(playbackControllerProvider.notifier);
    final fullscreen = videoState.isFullscreen();
    return SafeArea(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Material(
          color: Colors.black54,
          child: Row(children: [
            if (fullscreen)
              IconButton(
                color: Colors.white,
                tooltip: view.snapshot.playing ? l.pause : l.play,
                onPressed: view.loading || view.switchingQuality ? null : controller.toggle,
                icon: Icon(view.snapshot.playing ? AppIcons.pause : AppIcons.play),
              ),
            if (fullscreen)
              Expanded(child: PlaybackProgress(snapshot: view.snapshot,
                  enabled: view.canSeek, onSeek: controller.seek))
            else
              const Spacer(),
            IconButton(
              color: Colors.white,
              tooltip: fullscreen ? l.exitVideoFullscreen : l.videoFullscreen,
              onPressed: videoState.toggleFullscreen,
              icon: Icon(fullscreen ? Icons.fullscreen_exit : Icons.fullscreen),
            ),
          ]),
        ),
      ),
    );
  }
}
