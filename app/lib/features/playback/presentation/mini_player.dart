import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'package:tunehub_app/shared/theme/brand.dart';

import '../application/playback_controller.dart';
import 'playback_controls.dart';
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
    final status = playbackStatus(context, view);
    final subtitle = [
      playbackProvider(context, request),
      if (status != null)
        status
      else if (displayItem.artists.isNotEmpty)
        displayItem.artists.join(', '),
    ].join(' · ');
    final artwork = ref.watch(artworkAccessProvider);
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
                if (discovery.finding || discovery.exhausted)
                  SourceDiscoveryPanel(discovery: discovery, playback: view,
                      controller: controller, compact: true, onOpen: onOpen),
                if (view.loading || view.snapshot.buffering || view.switchingSource || view.recovering)
                  const LinearProgressIndicator(),
                Row(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: AppLocalizations.of(context)!.openNowPlaying,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Artwork(
                            access: artwork,
                            item: displayItem,
                            size: 44,
                            // Explicit alternate recordings retain their own art.
                            presentation: request.possible ? ArtworkContext.detail : ArtworkContext.thumbnail,
                          ),
                          trailing: const Icon(AppIcons.arrowsOutSimple, size: 16),
                          title: Text(
                            displayItem.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            subtitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: onOpen,
                        ),
                      ),
                    ),
                    PlaybackTransport(view: view, controller: controller),
                  ],
                ),
                if (view.canSeek)
                  PlaybackProgress(
                    key: ObjectKey(request),
                    snapshot: view.snapshot,
                    enabled: view.canSeek,
                    onSeek: controller.seek,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
