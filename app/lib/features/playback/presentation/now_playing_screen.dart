import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/library/presentation/personal_artwork.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/shared/widgets/brand_assets.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';
import 'package:tunehub_app/shared/widgets/item_actions.dart';
import 'package:tunehub_app/features/library/presentation/add_to_collection.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'queue_sheet.dart';
import '../../offline_media/presentation/offline_media_page.dart';
import '../../offline_media/application/network_availability.dart';
import '../../offline_media/application/offline_media_providers.dart';
import '../application/playback_controller.dart';
import '../application/playback_discovery.dart';
import '../domain/playback_backend.dart';
import 'playback_controls.dart';
import 'player_sheets.dart';
import 'source_discovery_panel.dart';

class NowPlayingScreen extends ConsumerStatefulWidget {
  const NowPlayingScreen({super.key});

  @override
  ConsumerState<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends ConsumerState<NowPlayingScreen> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  // Avoid a rubber-band excursion at the iOS content boundary while
  // playback snapshots rebuild the screen.
  ScrollPhysics? _physics(BuildContext context) =>
      Theme.of(context).platform == TargetPlatform.iOS
          ? const ClampingScrollPhysics()
          : null;

  @override
  Widget build(BuildContext context) {
    final view = ref.watch(playbackControllerProvider);
    final controller = ref.read(playbackControllerProvider.notifier);
    final offline = ref.watch(offlineMediaStoreProvider) != null &&
        ref.watch(offlineNavigationProvider).value == true;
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
            : SingleChildScrollView(
                key: const PageStorageKey('now-playing-discovery-scroll'),
                controller: _scroll, primary: false, physics: _physics(context),
                padding: const EdgeInsets.all(BrandSpace.lg),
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
        if (!offline) AddToCollectionButton(item: request.possible ? request.item : item,
            preferredProvider: request.source.provider),
        if (!offline) const QueueButton(),
        const OfflineMediaButton(trackOnly: true),
        if (!offline && request.offlineAssetId == null) ItemActions(item: request.possible ? request.item : item,
          origin: ItemActionOrigin.nowPlaying, preferredProvider: request.source.provider,
          explicitCandidate: request.possible),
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
                  ? PersonalArtwork(key: ObjectKey(request), access: access, item: item,
                      preferredProvider: request.source.provider,
                      size: size, presentation: ArtworkContext.detail)
                  : AspectRatio(aspectRatio: 16 / 9, child: Video(
                      key: ObjectKey(video), controller: video,
                      fit: BoxFit.contain,
                      alignment: Alignment.center,
                      fill: Colors.black,
                      controls: _buildVideoSessionControls,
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
                if (!offline && request.offlineAssetId == null && !request.possible) IconButton(tooltip: l.viewDetails, icon: const Icon(AppIcons.info),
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
              if (request.offlineAssetId != null)
                Text(l.offlineAvailable, style: theme.textTheme.labelLarge),
              if (request.possible)
                Padding(padding: const EdgeInsets.only(top: BrandSpace.sm),
                  child: Semantics(liveRegion: true, child: Text(l.queueUnverifiedPlayback))),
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
              if (!offline && request.offlineAssetId == null) const QueueTransport(),
              const SizedBox(height: BrandSpace.lg),
              if (!offline && request.offlineAssetId == null && view.quality != null)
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
              if (!offline && request.offlineAssetId == null) Wrap(spacing: BrandSpace.sm, runSpacing: BrandSpace.sm, children: [
                OutlinedButton.icon(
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
              if (!offline && request.offlineAssetId == null && view.quality != null && !view.qualities.any((q) => q.mode == PlaybackMode.video))
                Padding(padding: const EdgeInsets.only(top: BrandSpace.sm),
                  child: Text(l.noCompatibleVideo, style: theme.textTheme.bodySmall)),
              if (!offline && (discovery.finding || discovery.exhausted))
                SourceDiscoveryPanel(discovery: discovery, playback: view,
                    controller: controller, compact: true),
              if (!offline && view.rejectedSource != null)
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
            controller: _scroll,
            primary: false,
            physics: _physics(context),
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

// Keep the controls builder stable across position/buffering updates. The
// plugin shares its video view parameters with the fullscreen route.
Widget _buildVideoSessionControls(VideoState state) =>
    _VideoSessionControls(videoState: state);

/// Fullscreen transport uses the existing application session. media_kit
/// still owns native fullscreen entry/exit and the shared VideoController.
class _VideoSessionControls extends ConsumerWidget {
  const _VideoSessionControls({required this.videoState});
  final VideoState videoState;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(playbackControllerProvider);
    final controller = ref.read(playbackControllerProvider.notifier);
    return VideoSessionControlOverlay(
      // Read the fullscreen state from this route, not the shared notifier.
      fullscreen: isFullscreen(context),
      snapshot: view.snapshot,
      canToggle: canToggleTransport(view),
      canSeek: view.canSeek,
      onToggle: controller.toggle,
      onSeek: controller.seek,
      onFullscreen: videoState.toggleFullscreen,
    );
  }
}

/// Only the bottom strip paints a background; the rest of the video
/// surface stays visible and is not covered by Material.
class VideoSessionControlOverlay extends StatelessWidget {
  const VideoSessionControlOverlay({
    super.key,
    required this.fullscreen,
    required this.snapshot,
    required this.canToggle,
    required this.canSeek,
    required this.onToggle,
    required this.onSeek,
    required this.onFullscreen,
  });

  final bool fullscreen, canToggle, canSeek;
  final PlaybackSnapshot snapshot;
  final VoidCallback onToggle, onFullscreen;
  final Future<void> Function(Duration) onSeek;
  static final _theme = Brand.theme(Brightness.dark);

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final fullscreenButton = IconButton(
      color: Colors.white,
      tooltip: fullscreen ? l.exitVideoFullscreen : l.videoFullscreen,
      onPressed: onFullscreen,
      icon: Icon(fullscreen ? AppIcons.fullscreenExit : AppIcons.fullscreen),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        if (fullscreen)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Theme(
              data: _theme,
              child: Material(
                key: const Key('video-fullscreen-control-bar'),
                color: Brand.night.withValues(alpha: .86),
                child: SafeArea(
                  top: false,
                  minimum: const EdgeInsets.symmetric(horizontal: BrandSpace.sm),
                  child: SizedBox(
                    height: 56,
                    child: Row(
                      children: [
                        IconButton(
                          color: Colors.white,
                          tooltip: snapshot.playing ? l.pause : l.play,
                          onPressed: canToggle ? onToggle : null,
                          icon: Icon(snapshot.playing ? AppIcons.pause : AppIcons.play),
                        ),
                        Expanded(
                          child: PlaybackProgress(
                            snapshot: snapshot,
                            enabled: canSeek,
                            onSeek: onSeek,
                          ),
                        ),
                        fullscreenButton,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          )
        else
          PositionedDirectional(
            end: BrandSpace.xs,
            bottom: BrandSpace.xs,
            child: Theme(
              data: _theme,
              child: Material(
                color: Brand.night.withValues(alpha: .8),
                shape: const CircleBorder(),
                child: fullscreenButton,
              ),
            ),
          ),
      ],
    );
  }
}
