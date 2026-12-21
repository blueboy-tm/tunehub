import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../../shared/theme/app_icons.dart';
import '../../../shared/theme/brand.dart';
import '../../../shared/widgets/collection_tile.dart';
import '../../artwork/application/artwork_access.dart';
import '../../artwork/presentation/artwork_view.dart';
import '../../settings/application/provider_policy_controller.dart';
import '../application/library_editor.dart';
import '../application/saved_items_controller.dart';
import '../domain/personal_playlist.dart';
import '../domain/local_track_reference.dart';
import '../application/local_track_provider.dart';

class PlaylistCover extends ConsumerWidget {
  const PlaylistCover({super.key, required this.playlist, this.size = 48});
  final PersonalPlaylist playlist;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fallback = CollectionArtworkPlaceholder(
      size: size,
      icon: AppIcons.queue,
    );
    final bytes = playlist.coverBytes;
    // A custom playlist image is authoritative and requires no track artwork.
    final Widget content;
    if (bytes != null) {
      content = Image.memory(
        bytes,
        fit: BoxFit.cover,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => fallback,
      );
    } else if (playlist.tracks.isEmpty) {
      content = fallback;
    } else {
      final access = ref.watch(artworkAccessProvider);
      final policy = ref.watch(providerPolicyControllerProvider);
      final saved = ref.watch(librarySnapshotProvider).asData?.value;
      final scale = MediaQuery.devicePixelRatioOf(context);
      // Bound file reads for a cover while retaining the playlist's order.
      final localCovers = <String, File?>{
        for (final link in playlist.tracks
            .where((slot) => slot.entry.reference.provider == localTrackProvider)
            .map((slot) => slot.entry.reference.url)
            .toSet().take(24))
          link: ref.watch(localTrackArtworkProvider(link)).asData?.value,
      };
      content = ListenableBuilder(
        listenable: access,
        builder: (context, _) {
          final tiles = <Widget>[];
          final seen = <String>{};
          for (final slot in playlist.tracks) {
            final item = slot.entry.project(
              policy.enabled,
              priority: policy.priority,
            );
            if (item == null) continue;
            final reference = savedItemReference(item, policy);
            final custom = personalCoverFor(saved, reference);
            if (custom != null) {
              if (!seen.add('personal:${reference!.key}')) continue;
              tiles.add(
                ClipRect(
                  child: Image.memory(
                    custom.bytes,
                    fit: BoxFit.cover,
                    excludeFromSemantics: true,
                    errorBuilder: (_, _, _) => fallback,
                  ),
                ),
              );
            } else if (item.links[localTrackProvider] case final reference?) {
              final file = localCovers[reference];
              if (file == null || !seen.add(reference)) continue;
              tiles.add(Image.file(file, fit: BoxFit.cover,
                  excludeFromSemantics: true, errorBuilder: (_, _, _) => fallback));
            } else {
              final projected = access.projectItem(item);
              if (projected == null) continue;
              final candidates =
                  selectArtwork(
                        projected,
                        access.priority,
                        access.enabled,
                        artworkSourceTarget(
                          size,
                          scale,
                          ArtworkContext.thumbnail,
                        ),
                        ArtworkContext.thumbnail,
                      )
                      .where(
                        (image) =>
                            access.artworkAllowed(image['provider'] as String),
                      )
                      .toList();
              final first = candidates.firstOrNull;
              if (first == null || !seen.add(first['url'] as String)) continue;
              tiles.add(
                LayoutBuilder(
                  key: ValueKey(slot.id),
                  builder: (_, bounds) => Artwork(
                    access: access,
                    item: projected,
                    variants: candidates,
                    size: bounds.biggest.longestSide,
                    cornerRadius: 0,
                  ),
                ),
              );
            }
            if (tiles.length == 4) break;
          }
          return switch (tiles.length) {
            0 => fallback,
            1 => tiles.single,
            2 => _split(tiles[0], tiles[1]),
            3 => _split(tiles[0], _split(tiles[1], tiles[2], vertical: true)),
            _ => _split(
              _split(tiles[0], tiles[1], vertical: true),
              _split(tiles[2], tiles[3], vertical: true),
            ),
          };
        },
      );
    }
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(BrandRadius.control),
          child: ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: content,
          ),
        ),
      ),
    );
  }

  static Widget _split(Widget first, Widget second, {bool vertical = false}) =>
      Flex(
        direction: vertical ? Axis.vertical : Axis.horizontal,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: first),
          SizedBox(width: vertical ? 0 : 1, height: vertical ? 1 : 0),
          Expanded(child: second),
        ],
      );
}
