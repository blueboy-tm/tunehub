import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/shared/widgets/brand_assets.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';
import 'package:tunehub_app/shared/widgets/item_actions.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import '../application/playback_controller.dart';
import '../application/playback_discovery.dart';
import '../domain/playback_backend.dart';
import 'playback_controls.dart';
import 'player_sheets.dart';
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
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    if (request == null) {
      return Scaffold(
        appBar: AppBar(title: Text(l.nowPlaying)),
        body: SafeArea(child: discovery.item == null
            ? Center(child: Text(l.nothingPlaying))
            : SingleChildScrollView(padding: const EdgeInsets.all(BrandSpace.lg),
                child: SourceDiscoveryPanel(discovery: discovery, playback: view,
                    controller: controller))),
      );
    }
    final item = discovery.matches(request) ? discovery.item! : request.item;
    final access = ref.watch(artworkAccessProvider);
    final status = playbackStatus(context, view);
    final busy = view.loading || view.snapshot.buffering || view.switchingQuality ||
        view.switchingSource || view.recovering;
    final canChangeMode = view.phase == PlaybackPhase.active && !view.switchingQuality &&
        !view.switchingSource && !view.recovering;
    return Scaffold(
      appBar: AppBar(title: Text(l.nowPlaying), actions: [
        if (!request.possible) ItemActions(item: item),
      ]),
      body: DecoratedBox(
        decoration: BoxDecoration(gradient: Brand.heroGradient(theme, Directionality.of(context))),
        child: SafeArea(child: LayoutBuilder(builder: (context, constraints) {
          final wide = constraints.maxWidth >= 900 &&
              MediaQuery.textScalerOf(context).scale(14) <= 21;
          final width = (constraints.maxWidth - 2 * BrandSpace.lg).clamp(1.0, wide ? 1100.0 : 480.0);
          final panelWidth = wide ? (width - BrandSpace.xxl) / 2 : width;
          final mediaLimit = wide ? 400.0 : (constraints.maxHeight * .55).clamp(120.0, 400.0);
          final size = panelWidth.clamp(1.0, mediaLimit).toDouble();
          final media = Center(child: SizedBox(width: size,
            child: ClipRRect(borderRadius: BorderRadius.circular(BrandRadius.hero),
              child: video == null
                  ? Artwork(key: ObjectKey(request), access: access, item: item,
                      size: size, presentation: ArtworkContext.detail)
                  : AspectRatio(aspectRatio: 16 / 9, child: Video(
                      key: ObjectKey(video), controller: video,
                      controls: (state) => _VideoSessionControls(videoState: state),
                      wakelock: false, pauseUponEnteringBackgroundMode: false,
                      resumeUponEnteringForegroundMode: false,
                    )),
            ),
          ));
          final controls = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Semantics(header: true, child: Text(item.name, style: theme.textTheme.headlineMedium)),
                  if (item.artists.isNotEmpty)
                    Text(item.artists.join(', '), style: theme.textTheme.bodyLarge),
                ])),
                if (!request.possible) IconButton(tooltip: l.viewDetails, icon: const Icon(AppIcons.info),
                    onPressed: () => showDetail(context, item)),
              ]),
              const SizedBox(height: BrandSpace.md),
              Wrap(
                key: const Key('now-playing-current-source'),
                spacing: BrandSpace.sm, runSpacing: BrandSpace.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ProviderMark(provider: request.source.provider),
                  Text(playbackProvider(context, request), style: theme.textTheme.labelLarge),
                  if (view.quality != null)
                    Text(view.loading ? l.qualityTarget(playbackQualityLabel(context, view.quality!))
                        : playbackQualityLabel(context, view.quality!), style: theme.textTheme.bodySmall),
                ],
              ),
              if (status != null || view.switchingQuality || view.qualitySwitchFailed)
                Padding(padding: const EdgeInsets.only(top: BrandSpace.sm),
                  child: Semantics(liveRegion: true, child: Text([
                    ?status,
                    if (view.switchingQuality) l.switchingQuality,
                    if (view.qualitySwitchFailed) l.couldNotSwitchQuality,
                  ].join('\n')))),
              const SizedBox(height: BrandSpace.sm),
              CatalogProgress(active: busy),
              PlaybackProgress(key: ObjectKey(request), snapshot: view.snapshot,
                  enabled: view.canSeek, onSeek: controller.seek),
              Center(child: PlaybackTransport(view: view, controller: controller, large: true)),
              const SizedBox(height: BrandSpace.lg),
              if (view.quality != null)
                Wrap(spacing: BrandSpace.sm, runSpacing: BrandSpace.sm, children: [
                  for (final mode in PlaybackMode.values)
                    Builder(builder: (context) {
                      final next = view.qualities.where((q) => q.mode == mode).firstOrNull;
                      return ChoiceChip(
                        avatar: Icon(mode == PlaybackMode.audio ? AppIcons.headphones : AppIcons.videoCamera),
                        label: Text(mode == PlaybackMode.audio ? l.qualityMusic : l.video),
                        selected: view.quality?.mode == mode,
                        onSelected: canChangeMode && next != null
                            ? (selected) {
                                if (selected) controller.switchQuality(next);
                              }
                            : null,
                      );
                    }),
                ]),
              const SizedBox(height: BrandSpace.sm),
              Wrap(spacing: BrandSpace.sm, runSpacing: BrandSpace.sm, children: [
                if (!request.possible) OutlinedButton.icon(
                  key: const Key('open-source-picker'), icon: const Icon(AppIcons.arrowsClockwise),
                  label: Text(l.sourceSelection),
                  onPressed: () => openSourcePicker(context, item: item),
                ),
                if (view.quality != null)
                  OutlinedButton.icon(
                    key: const Key('open-quality-picker'), icon: Icon(
                        view.quality!.mode == PlaybackMode.video ? AppIcons.videoCamera : AppIcons.headphones),
                    label: Text(l.quality),
                    onPressed: () => openQualityPicker(context),
                  ),
              ]),
              if (view.quality != null && !view.qualities.any((q) => q.mode == PlaybackMode.video))
                Padding(padding: const EdgeInsets.only(top: BrandSpace.sm),
                  child: Text(l.noCompatibleVideo, style: theme.textTheme.bodySmall)),
              if (discovery.finding || discovery.exhausted)
                SourceDiscoveryPanel(discovery: discovery, playback: view,
                    controller: controller, compact: true),
              if (view.rejectedSource != null)
                TextButton(onPressed: () => openSourcePicker(context, item: item),
                    child: Text(view.sourceIssue == SourceSwitchIssue.timelineMismatch
                        ? l.sourceTimelineMismatch : l.sourceSwitchFailed)),
              const SizedBox(height: BrandSpace.lg),
              Row(children: [
                Text(l.volume),
                Expanded(child: Semantics(label: l.volume, child: Slider(
                  key: const Key('now-playing-volume'),
                  value: view.volume, max: 100, divisions: 100,
                  semanticFormatterCallback: (value) => l.percentage(
                    MaterialLocalizations.of(context).formatDecimal(value.round())),
                  onChanged: controller.setVolume,
                ))),
                Text(l.percentage(MaterialLocalizations.of(context).formatDecimal(view.volume.round()))),
              ]),
            ],
          );
          return SingleChildScrollView(
            key: const PageStorageKey('now-playing-scroll'),
            padding: const EdgeInsets.all(BrandSpace.lg),
            child: Center(child: Flex(
              direction: wide ? Axis.horizontal : Axis.vertical,
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: panelWidth, child: media),
                if (wide) const SizedBox(width: BrandSpace.xxl)
                else const SizedBox(height: BrandSpace.xl),
                SizedBox(width: panelWidth, child: controls),
              ],
            )),
          );
        })),
      ),
    );
  }
}

/// All fullscreen transport uses the existing application session, not the
/// plugin's direct Player controls. The plugin owns fullscreen navigation
/// and restoration; no additional VideoController or Player is created.
class _VideoSessionControls extends ConsumerWidget {
  const _VideoSessionControls({required this.videoState});
  final VideoState videoState;
  static final _theme = Brand.theme(Brightness.dark);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final view = ref.watch(playbackControllerProvider);
    final controller = ref.read(playbackControllerProvider.notifier);
    final fullscreen = videoState.isFullscreen();
    return SafeArea(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Theme(
          data: _theme,
          child: Material(
          color: Brand.night,
          child: Row(children: [
            if (fullscreen)
              IconButton(
                color: Colors.white,
                tooltip: view.snapshot.playing ? l.pause : l.play,
                onPressed: canToggleTransport(view) ? controller.toggle : null,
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
              icon: Icon(fullscreen ? AppIcons.fullscreenExit : AppIcons.fullscreen),
            ),
          ]),
          ),
        ),
      ),
    );
  }
}
