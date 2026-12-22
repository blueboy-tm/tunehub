import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/library/presentation/personal_artwork.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';

import '../application/playback_controller.dart';
import 'playback_controls.dart';
import 'queue_sheet.dart';
import '../application/playback_discovery.dart';
import 'source_discovery_panel.dart';

/// Lives above navigation routes, not inside the search/detail screens.
class MiniPlayer extends ConsumerWidget {
  const MiniPlayer({super.key, required this.onOpen});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(playbackControllerProvider);
    final request = view.request;
    final discovery = ref.watch(playbackDiscoveryProvider);
    final controller = ref.read(playbackControllerProvider.notifier);
    if (request == null) {
      return discovery.item == null ? const SizedBox.shrink() : Material(
        child: SafeArea(top: false, child: SourceDiscoveryPanel(discovery: discovery,
            playback: view, controller: controller, compact: true, onOpen: onOpen)),
      );
    }
    final displayItem = discovery.matches(request) ? discovery.item! : request.item;
    final l = AppLocalizations.of(context)!;
    final status = discovery.exhausted ? l.sourceDiscoveryExhausted
        : discovery.finding ? l.findingPlaybackSource
        : view.switchingQuality ? l.switchingQuality
        : playbackStatus(context, view);
    final subtitle = [
      playbackProvider(context, request),
      if (status != null)
        status
      else if (displayItem.artists.isNotEmpty)
        displayItem.artists.join(', '),
    ].join(' · ');
    final artwork = ref.watch(artworkAccessProvider);
    final theme = Theme.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final narrow = MediaQuery.sizeOf(context).width < 360;
    final snapshot = view.snapshot;
    final duration = snapshot.duration.inMilliseconds;
    final progress = duration > 0 ? (snapshot.position.inMilliseconds / duration).clamp(0.0, 1.0).toDouble() : null;
    return Material(
      elevation: 0,
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: Brand.panelGradient(Theme.of(context)),
          border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: BrandSpace.md, vertical: BrandSpace.xs),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: 4,
                  child: view.loading || snapshot.buffering || view.switchingSource ||
                          view.recovering || view.switchingQuality || discovery.finding
                      ? const CatalogProgress(active: true)
                      : progress == null
                          ? null
                          : Directionality(
                              textDirection: TextDirection.ltr,
                              child: LinearProgressIndicator(
                                key: const Key('mini-player-progress'),
                                value: progress,
                                minHeight: 2,
                                semanticsLabel: l.playbackPosition,
                              ),
                            ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: AppLocalizations.of(context)!.openNowPlaying,
                        child: GestureDetector(
                          onVerticalDragEnd: (details) {
                            if ((details.primaryVelocity ?? 0) < -150) onOpen();
                          },
                          child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: SizedBox.square(dimension: 48, child: AnimatedSwitcher(
                            duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 180),
                            child: PersonalArtwork(key: ObjectKey(request), access: artwork, item: displayItem, size: 48,
                                preferredProvider: request.source.provider,
                                presentation: request.possible ? ArtworkContext.detail : ArtworkContext.thumbnail),
                          )),
                          trailing: narrow ? null : Icon(
                            AppIcons.arrowsOutSimple,
                            key: const Key('mini-player-expand'),
                            color: theme.colorScheme.onSurfaceVariant,
                            size: 18,
                          ),
                          title: Text(
                            displayItem.name,
                            style: theme.textTheme.titleMedium,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                          onTap: onOpen,
                        ),
                        ),
                      ),
                    ),
                    const SizedBox(width: BrandSpace.md),
                    if (MediaQuery.sizeOf(context).width >= 600) const QueueButton(),
                    PlaybackTransport(
                      view: view, controller: controller, showStop: !narrow,
                    ),
                  ],
                ),
                Directionality(textDirection: TextDirection.ltr, child: Align(
                    alignment: Alignment.centerRight,
                    child: Text(playbackTime(snapshot.position), style: theme.textTheme.labelSmall),
                  )),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
