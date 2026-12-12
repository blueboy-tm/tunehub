import 'package:flutter/material.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'package:tunehub_app/shared/widgets/item_actions.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';

class ProviderStatus extends StatelessWidget {
  final Discovery discovery;
  final Map statuses;
  const ProviderStatus({
    super.key,
    required this.discovery,
    required this.statuses,
  });

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 10,
    runSpacing: 5,
    children: [
      for (final provider in discovery.priority)
        Builder(
          builder: (context) {
            final status = !discovery.enabled.contains(provider)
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

class ItemTile extends StatelessWidget {
  final Discovery discovery;
  final MusicItem item;
  final int? position;
  const ItemTile({
    super.key,
    required this.discovery,
    required this.item,
    this.position,
  });

  @override
  Widget build(BuildContext context) {
    final image = selectArtwork(
      item,
      discovery.priority,
      discovery.enabled,
      artworkSourceTarget(44, MediaQuery.devicePixelRatioOf(context),
          ArtworkContext.thumbnail),
      ArtworkContext.thumbnail,
    ).firstOrNull;
    return ListTile(
      leading: position == null || image != null
          ? Artwork(discovery: discovery, item: item, size: 44)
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
          if (item.source['candidate'] == true)
            tr(context, 'Unverified candidate', 'نتیجهٔ تأییدنشده'),
          if (item.source['credit_role'] == 'featured')
            tr(context, 'Featured artist', 'هنرمند مهمان'),
          if (item.artists.isNotEmpty) item.artists.join(', '),
          discovery.priority
              .where(item.links.containsKey)
              .map((key) => providerNames[key])
              .join(' · '),
        ].where((value) => value.isNotEmpty).join('\n'),
      ),
      trailing: ItemActions(discovery: discovery, item: item),
      onTap: () => showDetail(context, discovery, item),
    );
  }
}
