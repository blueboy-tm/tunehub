import '../../library/application/local_track_attachments.dart';
import '../../library/presentation/download_manager_page.dart';
import '../../library/domain/local_track_attachment.dart';
import '../../settings/application/provider_policy_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/library/presentation/personal_artwork.dart';
import 'package:tunehub_app/features/library/application/local_track_provider.dart';
import 'package:tunehub_app/features/library/domain/local_track_reference.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/shared/widgets/brand_assets.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';
import 'package:tunehub_app/shared/widgets/item_actions.dart';
import 'package:tunehub_app/features/library/presentation/add_to_collection.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'queue_sheet.dart';
import '../application/playback_controller.dart';
import '../application/playback_selection.dart';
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
    final request = view.request;
    final discovery = ref.watch(playbackDiscoveryProvider);
    final video = ref.watch(playbackVideoControllerProvider);
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    if (request == null) {
      return Scaffold(
        appBar: AppBar(title: Text(l.nowPlaying)),
        body: SafeArea(
          child: discovery.item == null
              ? Center(child: Text(l.nothingPlaying))
              : SingleChildScrollView(
                  key: const PageStorageKey('now-playing-discovery-scroll'),
                  controller: _scroll,
                  primary: false,
                  physics: _physics(context),
                  padding: const EdgeInsets.all(BrandSpace.lg),
                  child: SourceDiscoveryPanel(
                    discovery: discovery,
                    playback: view,
                    controller: controller,
                  ),
                ),
        ),
      );
    }
    final activeItem = discovery.matches(request)
        ? discovery.item!
        : request.item;
    final attachments = ref.watch(localTrackAttachmentsProvider).asData?.value;
    final item = attachments == null
        ? activeItem
        : withAttachedAudio(activeItem, attachments);
    final discoveryTarget = discovery.finding || discovery.exhausted
        ? discovery.item ?? item
        : item;
    final local = request.source.provider == localTrackProvider;
    final policy = ref.watch(providerPolicyControllerProvider);
    final hasOnlineSource = item.links.keys.any(policy.enabled.contains);
    final tags = local
        ? ref.watch(localTrackTagsProvider(request.source.url)).asData?.value
        : null;
    final access = ref.watch(artworkAccessProvider);
    // The fixed-height progress strip already signals transient buffering.
    // A conditional text row shifts the transport/settings during seeks.
    final status = playbackStatus(context, view, showBuffering: false);
    final busy =
        view.loading ||
        view.snapshot.buffering ||
        view.switchingQuality ||
        view.switchingSource ||
        view.recovering;
    final canChangeMode =
        view.phase == PlaybackPhase.active &&
        !view.switchingQuality &&
        !view.switchingSource &&
        !view.recovering;
    return Scaffold(
      appBar: AppBar(
        title: Text(l.nowPlaying),
        actions: [
          const DownloadManagerButton(),
          AddToCollectionButton(
            item: request.possible ? request.item : item,
            preferredProvider: request.source.provider,
          ),
          ItemActions(
            item: request.possible ? request.item : item,
            origin: ItemActionOrigin.nowPlaying,
            preferredProvider: request.source.provider,
            explicitCandidate: request.possible,
          ),
        ],
      ),
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: Brand.heroGradient(theme, Directionality.of(context)),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide =
                  constraints.maxWidth >= 900 &&
                  MediaQuery.textScalerOf(context).scale(14) <= 21;
              final width = (constraints.maxWidth - 2 * BrandSpace.lg).clamp(
                1.0,
                wide ? 1100.0 : 480.0,
              );
              final panelWidth = wide ? (width - BrandSpace.xxl) / 2 : width;
              final mediaLimit = wide
                  ? 400.0
                  : (constraints.maxHeight *
                            (constraints.maxHeight < 550 ? .29 : .42))
                        .clamp(104.0, 380.0);
              final size = panelWidth.clamp(1.0, mediaLimit).toDouble();
              final media = Center(
                child: SizedBox(
                  width: size,
                  height: size,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(BrandRadius.hero),
                    child: video == null
                        ? PersonalArtwork(
                            key: ObjectKey(request),
                            access: access,
                            item: item,
                            preferredProvider: request.source.provider,
                            size: size,
                            presentation: ArtworkContext.detail,
                          )
                        : Center(
                            child: AspectRatio(
                              aspectRatio: 16 / 9,
                              child: Video(
                                key: ObjectKey(video),
                                controller: video,
                                fit: BoxFit.contain,
                                alignment: Alignment.center,
                                fill: Colors.black,
                                controls: _buildVideoSessionControls,
                                wakelock: false,
                                pauseUponEnteringBackgroundMode: false,
                                resumeUponEnteringForegroundMode: false,
                              ),
                            ),
                          ),
                  ),
                ),
              );
              final controls = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Semantics(
                              header: true,
                              child: Text(
                                item.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: wide
                                    ? theme.textTheme.headlineMedium
                                    : theme.textTheme.headlineSmall,
                              ),
                            ),
                            if (item.artists.isNotEmpty)
                              Text(
                                item.artists.join(', '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyLarge,
                              ),
                          ],
                        ),
                      ),
                      if (!request.possible && (!local || hasOnlineSource))
                        IconButton(
                          tooltip: l.viewDetails,
                          icon: const Icon(AppIcons.info),
                          onPressed: () => showDetail(context, item),
                        ),
                    ],
                  ),
                  const SizedBox(height: BrandSpace.sm),
                  CatalogProgress(active: busy),
                  PlaybackProgress(
                    key: ObjectKey(request),
                    snapshot: view.snapshot,
                    enabled: view.canSeek,
                    onSeek: controller.seek,
                  ),
                  QueueTransport(
                    toggle: PlaybackTransport(
                      view: view,
                      controller: controller,
                      showStop: false,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: BrandSpace.xs),
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      spacing: BrandSpace.sm,
                      runSpacing: BrandSpace.xs,
                      children: [
                        TextButton.icon(
                          key: const Key('now-playing-open-queue'),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            tapTargetSize: MaterialTapTargetSize.padded,
                          ),
                          onPressed: () => showMusicQueue(context),
                          icon: const Icon(AppIcons.queue),
                          label: Text(l.musicQueue),
                        ),
                        TextButton.icon(
                          key: const Key('playback-stop'),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            tapTargetSize: MaterialTapTargetSize.padded,
                          ),
                          onPressed: controller.stop,
                          icon: const Icon(AppIcons.stop),
                          label: Text(l.stop),
                        ),
                      ],
                    ),
                  ),
                  if (request.possible)
                    Padding(
                      padding: const EdgeInsets.only(top: BrandSpace.sm),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(l.queueUnverifiedPlayback),
                      ),
                    ),
                  const SizedBox(height: BrandSpace.lg),
                  if (local &&
                      !hasOnlineSource &&
                      view.qualities.length <= 1 &&
                      !view.qualities.any(
                        (q) => q.mode == PlaybackMode.video,
                      ) &&
                      (attachments == null ||
                          request.item.links.length == 1 ||
                          !view.qualities.any(
                            (q) =>
                                q.localReference != null &&
                                qualitySlotsForFile(
                                  item,
                                  attachments,
                                  q.localReference!,
                                ).isNotEmpty,
                          )))
                    _PlayerSettingsSurface(
                      child: ListTile(
                        leading: const Icon(AppIcons.localAudio),
                        title: Text(
                          view.rejectedSource != null
                              ? (view.sourceIssue ==
                                        SourceSwitchIssue.timelineMismatch
                                    ? l.sourceTimelineMismatch
                                    : l.sourceSwitchFailed)
                              : discovery.exhausted
                              ? l.sourceDiscoveryExhausted
                              : discovery.finding
                              ? l.findingPlaybackSource
                              : status ?? l.localAudioSource,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing:
                            hasOnlineSource ||
                                discovery.finding ||
                                discovery.exhausted ||
                                view.rejectedSource != null
                            ? IconButton(
                                tooltip: l.sourceSelection,
                                icon: const Icon(AppIcons.headphones),
                                onPressed: () => openSourcePicker(
                                  context,
                                  item: discoveryTarget,
                                ),
                              )
                            : null,
                        onTap:
                            hasOnlineSource ||
                                discovery.finding ||
                                discovery.exhausted ||
                                view.rejectedSource != null
                            ? () => openSourcePicker(
                                context,
                                item: discoveryTarget,
                              )
                            : null,
                        subtitle: tags?['album'] is String
                            ? Text(tags!['album'] as String)
                            : null,
                      ),
                    )
                  else
                    _StreamOptions(
                      item: discoveryTarget,
                      request: request,
                      view: view,
                      controller: controller,
                      canChangeMode: canChangeMode,
                      sourceStatus: view.rejectedSource != null
                          ? (view.sourceIssue ==
                                    SourceSwitchIssue.timelineMismatch
                                ? l.sourceTimelineMismatch
                                : l.sourceSwitchFailed)
                          : discovery.exhausted
                          ? l.sourceDiscoveryExhausted
                          : discovery.finding
                          ? l.findingPlaybackSource
                          : status,
                    ),
                  const SizedBox(height: BrandSpace.sm),
                  _VolumePanel(
                    value: view.volume,
                    onChanged: controller.setVolume,
                  ),
                ],
              );
              return SingleChildScrollView(
                key: const PageStorageKey('now-playing-scroll'),
                controller: _scroll,
                primary: false,
                physics: _physics(context),
                padding: const EdgeInsets.fromLTRB(
                  BrandSpace.lg,
                  BrandSpace.md,
                  BrandSpace.lg,
                  BrandSpace.xl,
                ),
                child: Center(
                  child: Flex(
                    direction: wide ? Axis.horizontal : Axis.vertical,
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: panelWidth, child: media),
                      if (wide)
                        const SizedBox(width: BrandSpace.xxl)
                      else
                        const SizedBox(height: BrandSpace.lg),
                      SizedBox(width: panelWidth, child: controls),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _PlayerSettingsSurface extends StatelessWidget {
  const _PlayerSettingsSurface({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(BrandRadius.card),
      side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
    ),
    clipBehavior: Clip.antiAlias,
    child: child,
  );
}

class _StreamOptions extends StatelessWidget {
  const _StreamOptions({
    required this.item,
    required this.request,
    required this.view,
    required this.controller,
    required this.canChangeMode,
    required this.sourceStatus,
  });

  final MusicItem item;
  final PlaybackRequest request;
  final PlaybackView view;
  final PlaybackController controller;
  final bool canChangeMode;
  final String? sourceStatus;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final quality = view.quality;
    return _PlayerSettingsSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (quality != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                BrandSpace.md,
                BrandSpace.md,
                BrandSpace.md,
                BrandSpace.sm,
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final stack =
                      constraints.maxWidth < 210 ||
                      MediaQuery.textScalerOf(context).scale(14) > 22;
                  return SegmentedButton<PlaybackMode>(
                    key: const Key('now-playing-mode'),
                    direction: stack ? Axis.vertical : Axis.horizontal,
                    expandedInsets: EdgeInsets.zero,
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      visualDensity: VisualDensity.standard,
                      padding: const EdgeInsets.symmetric(
                        horizontal: BrandSpace.sm,
                      ),
                    ),
                    segments: [
                      for (final mode in PlaybackMode.values)
                        ButtonSegment(
                          value: mode,
                          enabled:
                              canChangeMode &&
                              view.qualities.any((q) => q.mode == mode),
                          icon: Icon(
                            mode == PlaybackMode.audio
                                ? AppIcons.headphones
                                : AppIcons.videoCamera,
                            size: 18,
                          ),
                          label: Tooltip(
                            message:
                                mode == PlaybackMode.video &&
                                    !view.qualities.any((q) => q.mode == mode)
                                ? l.noCompatibleVideo
                                : mode == PlaybackMode.audio
                                ? l.qualityMusic
                                : l.video,
                            child: Text(
                              mode == PlaybackMode.audio
                                  ? l.qualityMusic
                                  : l.video,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                    ],
                    selected: {quality.mode},
                    onSelectionChanged: (selection) {
                      final mode = selection.single;
                      if (mode == quality.mode) return;
                      final next = view.qualities
                          .where((q) => q.mode == mode)
                          .firstOrNull;
                      if (canChangeMode && next != null) {
                        controller.switchQuality(next);
                      }
                    },
                  );
                },
              ),
            ),
            const Divider(height: 1),
          ],
          _StreamOptionRow(
            key: const Key('open-source-picker'),
            icon: const Icon(AppIcons.arrowsClockwise),
            label: l.sourceSelection,
            status: sourceStatus,
            value: Row(
              key: const Key('now-playing-current-source'),
              children: [
                if (request.source.provider == localTrackProvider)
                  const Icon(AppIcons.localAudio)
                else
                  ProviderMark(provider: request.source.provider),
                const SizedBox(width: BrandSpace.xs),
                Expanded(
                  child: Text(
                    playbackProvider(context, request),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            onTap: () => openSourcePicker(context, item: item),
          ),
          if (quality != null) ...[
            const Divider(height: 1),
            _StreamOptionRow(
              key: const Key('open-quality-picker'),
              icon: Icon(
                quality.mode == PlaybackMode.video
                    ? AppIcons.videoCamera
                    : AppIcons.headphones,
              ),
              label: l.quality,
              status: view.qualitySwitchFailed
                  ? l.couldNotSwitchQuality
                  : view.switchingQuality
                  ? l.switchingQuality
                  : null,
              value: Text(
                view.loading
                    ? l.qualityTarget(playbackQualityLabel(context, quality))
                    : playbackQualityLabel(context, quality),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: qualityDownloadTargetFor(request) != null
                  ? Tooltip(
                      message: l.qualityDownload,
                      child: const Icon(
                        AppIcons.downloadSimple,
                        key: Key('open-download-quality-picker'),
                      ),
                    )
                  : null,
              onTap: () => openQualityPicker(context),
            ),
          ],
        ],
      ),
    );
  }
}

class _StreamOptionRow extends StatelessWidget {
  const _StreamOptionRow({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.onTap,
    this.trailing,
    this.status,
  });
  final Icon icon;
  final String label;
  final Widget value;
  final VoidCallback onTap;
  final Widget? trailing;
  final String? status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: BrandSpace.md,
                vertical: BrandSpace.sm,
              ),
              child: Row(
                children: [
                  icon,
                  const SizedBox(width: BrandSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Tooltip(
                          message: status == null ? label : '$label\n$status',
                          child: Text(
                            status ?? label,
                            style: theme.textTheme.labelLarge,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(height: BrandSpace.xs),
                        DefaultTextStyle(
                          style: theme.textTheme.bodySmall!.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          child: value,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: BrandSpace.sm),
                  trailing ?? Icon(AppIcons.forward(context), size: 16),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _VolumePanel extends StatelessWidget {
  const _VolumePanel({required this.value, required this.onChanged});
  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    String percentage(double value) => l.percentage(
      MaterialLocalizations.of(context).formatDecimal(value.round()),
    );
    return _PlayerSettingsSurface(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              BrandSpace.md,
              BrandSpace.md,
              BrandSpace.md,
              0,
            ),
            child: Row(
              children: [
                ExcludeSemantics(
                  child: Icon(
                    value == 0 ? AppIcons.volumeMuted : AppIcons.volume,
                    size: 20,
                  ),
                ),
                const SizedBox(width: BrandSpace.sm),
                Expanded(
                  child: Text(l.volume, style: theme.textTheme.labelLarge),
                ),
                const SizedBox(width: BrandSpace.xs),
                Flexible(
                  child: ExcludeSemantics(
                    child: Text(
                      percentage(value),
                      style: theme.textTheme.labelMedium,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Semantics(
            label: l.volume,
            child: Slider(
              key: const Key('now-playing-volume'),
              value: value,
              max: 100,
              divisions: 100,
              semanticFormatterCallback: percentage,
              onChanged: onChanged,
            ),
          ),
        ],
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
                  minimum: const EdgeInsets.symmetric(
                    horizontal: BrandSpace.sm,
                  ),
                  child: SizedBox(
                    height: 56,
                    child: Row(
                      children: [
                        IconButton(
                          color: Colors.white,
                          tooltip: snapshot.playing ? l.pause : l.play,
                          onPressed: canToggle ? onToggle : null,
                          icon: Icon(
                            snapshot.playing ? AppIcons.pause : AppIcons.play,
                          ),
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
