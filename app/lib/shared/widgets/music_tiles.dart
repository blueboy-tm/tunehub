import 'package:flutter/material.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/application/playback_selection.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'package:tunehub_app/shared/widgets/item_actions.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';

class ProviderStatus extends ConsumerWidget {
  final Map statuses;
  const ProviderStatus({
    super.key,
    required this.statuses,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selection = ref.watch(providerPolicyControllerProvider);
    return Wrap(
    spacing: 10,
    runSpacing: 5,
    children: [
      for (final provider in selection.priority)
        Builder(
          builder: (context) {
            final status = !selection.enabled.contains(provider)
                ? 'disabled'
                : (statuses[provider] as Map?)?['status'] as String? ??
                      'pending';
            final icon = switch (status) {
              'ok' || 'resolved' => Icons.check_circle_outline,
              'pending' => Icons.more_horiz,
              'disabled' => Icons.remove_circle_outline,
              _ => Icons.info_outline,
            };
            return Tooltip(
              message:
                  '${providerNames[provider]} · ${status.replaceAll('_', ' ')}',
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    size: 15,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    provider == 'YM' ? 'YT Music' : providerNames[provider]!,
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ],
              ),
            );
          },
        ),
    ],
    );
  }
}

class ItemTile extends ConsumerWidget {
  final MusicItem item;
  final int? position;
  const ItemTile({
    super.key,
    required this.item,
    this.position,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selection = ref.watch(providerPolicyControllerProvider);
    final access = ref.watch(artworkAccessProvider);
    final playable = selectPlaybackSource(item, selection) != null;
    final image = selectArtwork(
      item,
      selection.priority,
      selection.enabled,
      artworkSourceTarget(44, MediaQuery.devicePixelRatioOf(context),
          ArtworkContext.thumbnail),
      ArtworkContext.thumbnail,
    ).firstOrNull;
    return ListTile(
      leading: position == null || image != null
          ? Artwork(access: access, item: item, size: 44)
          : SizedBox(
              width: 32,
              child: Text('$position', textAlign: TextAlign.center),
            ),
      title: Text(
        position != null && image != null
            ? '$position. ${item.name}'
            : item.name,
      ),
      subtitle: Text(
        [
          if (item.kind == MusicKind.track && !playable)
            tr(context, 'No playable source', 'منبع قابل پخش موجود نیست'),
          if (item.source['candidate'] == true)
            tr(context, 'Unverified candidate', 'نتیجهٔ تأییدنشده'),
          if (item.source['credit_role'] == 'featured')
            tr(context, 'Featured artist', 'هنرمند مهمان'),
          if (item.artists.isNotEmpty) item.artists.join(', '),
          selection.priority
              .where(item.links.containsKey)
              .map((key) => providerNames[key])
              .join(' · '),
        ].where((value) => value.isNotEmpty).join('\n'),
      ),
      trailing: ItemActions(item: item),
      onTap: playable
          ? () => ref.read(playbackControllerProvider.notifier).playTrack(item)
          : () => showDetail(context, item),
      onLongPress: item.kind == MusicKind.track ? () => showDetail(context, item) : null,
    );
  }
}
