import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';

import '../application/playback_controller.dart';
import 'playback_controls.dart';

/// Lives above navigation routes, not inside the search/detail screens.
class MiniPlayer extends ConsumerWidget {
  const MiniPlayer({super.key, required this.onOpen});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(playbackControllerProvider);
    final request = view.request;
    if (request == null) return const SizedBox.shrink();
    final controller = ref.read(playbackControllerProvider.notifier);
    final status = playbackStatus(context, view);
    final subtitle = [
      playbackProvider(context, request),
      if (status != null)
        status
      else if (request.item.artists.isNotEmpty)
        request.item.artists.join(', '),
    ].join(' · ');
    return Material(
      elevation: 8,
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (view.loading || view.snapshot.buffering)
                const LinearProgressIndicator(),
              Row(
                children: [
                  Expanded(
                    child: Tooltip(
                      message: tr(
                        context,
                        'Open Now Playing',
                        'باز کردن در حال پخش',
                      ),
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.music_note),
                        trailing: const Icon(Icons.open_in_full, size: 16),
                        title: Text(
                          request.item.name,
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
    );
  }
}
