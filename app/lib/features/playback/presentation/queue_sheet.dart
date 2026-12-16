import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';

import '../../../shared/theme/app_icons.dart';
import '../../../shared/widgets/collection_tile.dart';
import '../../../shared/widgets/context_actions.dart';
import '../../../shared/widgets/item_actions.dart';
import '../../artwork/application/artwork_access.dart';
import '../../library/presentation/personal_artwork.dart';
import '../../settings/application/provider_policy_controller.dart';
import '../application/music_queue.dart';
import '../application/playback_controller.dart';
import '../application/playback_selection.dart';
import '../application/playback_discovery.dart';
import '../application/quality_preferences.dart';

Future<void> showMusicQueue(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) =>
      const FractionallySizedBox(heightFactor: .8, child: _QueueSheet()),
);

class QueueButton extends ConsumerWidget {
  const QueueButton({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => IconButton(
    tooltip: AppLocalizations.of(context)!.musicQueue,
    icon: const Icon(AppIcons.queue),
    onPressed: () => showMusicQueue(context),
  );
}

class QueueTransport extends ConsumerWidget {
  const QueueTransport({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queue = ref.watch(musicQueueProvider);
    final controller = ref.read(playbackControllerProvider.notifier);
    final l = AppLocalizations.of(context)!;
    return Wrap(
      alignment: WrapAlignment.center,
      children: [
        IconButton(
          tooltip: l.queuePrevious,
          icon: const Icon(AppIcons.previous),
          onPressed: queue.previous.isEmpty ? null : controller.previousTrack,
        ),
        IconButton(
          tooltip: l.queueNext,
          icon: const Icon(AppIcons.next),
          onPressed: queue.upcoming.isEmpty && queue.repeat != QueueRepeat.all
              ? null
              : () => controller.nextTrack(),
        ),
        const QueueButton(),
      ],
    );
  }
}

class _QueueSheet extends ConsumerWidget {
  const _QueueSheet();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final q = ref.watch(musicQueueProvider);
    final controller = ref.read(musicQueueProvider.notifier);
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final request = ref.watch(
      playbackControllerProvider.select((view) => view.request),
    );
    final discover = ref.watch(playbackDiscoveryEntryProvider) != null;
    final policy = ref.watch(providerPolicyControllerProvider);
    final access = ref.watch(artworkAccessProvider);
    final current = request?.item;
    final fallback = ref.watch(possibleQueueFallbackProvider);
    final repeatLabel = switch (q.repeat) {
      QueueRepeat.off => l.queueRepeatOff,
      QueueRepeat.all => l.queueRepeatAll,
      QueueRepeat.one => l.queueRepeatOne,
    };
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: CustomScrollView(
          slivers: [
            SliverList.list(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l.musicQueue,
                        style: theme.textTheme.headlineMedium,
                      ),
                    ),
                    IconButton(
                      tooltip: l.queueShuffle,
                      icon: const Icon(AppIcons.shuffle),
                      onPressed: q.upcoming.length < 2
                          ? null
                          : controller.shuffleUpcoming,
                    ),
                    IconButton(
                      tooltip: repeatLabel,
                      icon: Icon(
                        q.repeat == QueueRepeat.one
                            ? AppIcons.repeatOnce
                            : AppIcons.repeat,
                        color: q.repeat == QueueRepeat.off
                            ? null
                            : theme.colorScheme.primary,
                      ),
                      onPressed: () => controller.setRepeat(
                        QueueRepeat.values[(q.repeat.index + 1) %
                            QueueRepeat.values.length],
                      ),
                    ),
                  ],
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l.queuePossibleFallback),
                  subtitle: Text(l.queuePossibleFallbackDescription),
                  value: fallback.value ?? false,
                  onChanged: fallback.isLoading ? null : (enabled) async {
                    try {
                      await ref.read(possibleQueueFallbackProvider.notifier).setEnabled(enabled);
                    } catch (_) {
                      if (context.mounted) {
                        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                          SnackBar(content: Text(l.libraryWriteFailed)));
                      }
                    }
                  },
                ),
                if (q.context != null)
                  Text(
                    l.queuePlayingFrom(q.context!),
                    style: theme.textTheme.bodySmall,
                  ),
                if (current != null) ...[
                  const SizedBox(height: 12),
                  Text(l.nowPlaying, style: theme.textTheme.titleMedium),
                  CollectionTile(
                    title: current.name,
                    subtitle: current.artists.join(', '),
                    artwork: (size) => PersonalArtwork(
                      access: access,
                      item: current,
                      size: size,
                    ),
                    actions: ItemActions(
                      item: current,
                      origin: ItemActionOrigin.queue,
                      preferredProvider: request?.source.provider,
                      explicitCandidate: request?.possible == true,
                    ),
                  ),
                ],
                const Divider(),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l.queueUpNext,
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    if (current == null && q.upcoming.isNotEmpty)
                      IconButton(
                        tooltip: l.play,
                        icon: const Icon(AppIcons.play),
                        onPressed: () => ref
                            .read(playbackControllerProvider.notifier)
                            .nextTrack(),
                      ),
                    TextButton(
                      onPressed: q.upcoming.isEmpty
                          ? null
                          : controller.clearUpcoming,
                      child: Text(l.queueClear),
                    ),
                  ],
                ),
              ],
            ),
            if (q.upcoming.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: Text(l.queueEmpty)),
              )
            else
              SliverReorderableList(
                itemCount: q.upcoming.length,
                onReorderItem: (oldIndex, newIndex) =>
                    controller.reorder(q.upcoming[oldIndex].id, newIndex),
                itemBuilder: (context, index) {
                  final entry = q.upcoming[index], item = entry.item;
                  final eligible =
                      selectPlaybackSource(item, policy) != null ||
                      (discover && canDiscoverPlayback(item, policy));
                  final menu = GlobalKey<ContextActionsButtonState>();
                  return CollectionTile(
                    key: ValueKey(entry.id),
                    title: item.name,
                    artwork: (size) =>
                        PersonalArtwork(access: access, item: item, size: size),
                    subtitle: [
                      item.artists.join(', '),
                      if (entry.manual) l.queueManual,
                      if (!eligible) l.noPlayableSource,
                    ].where((s) => s.isNotEmpty).join(' · '),
                    onMenu: () => menu.currentState?.open(),
                    actions: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ItemActions(
                          item: item,
                          menuKey: menu,
                          origin: ItemActionOrigin.queue,
                          remove: ItemMenuAction(
                            l.queueRemove,
                            AppIcons.trash,
                            () => controller.remove(entry.id),
                            destructive: true,
                          ),
                        ),
                        ReorderableDragStartListener(
                          index: index,
                          child: const SizedBox.square(
                            dimension: 48,
                            child: Icon(AppIcons.dragHandle),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}
