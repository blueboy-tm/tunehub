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
  builder: (_) => const FractionallySizedBox(
    key: Key('music-queue-sheet'),
    heightFactor: .8,
    child: _QueueSheet(),
  ),
);

class QueueButton extends StatelessWidget {
  const QueueButton({super.key});

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: AppLocalizations.of(context)!.musicQueue,
    icon: const Icon(AppIcons.queue),
    onPressed: () => showMusicQueue(context),
  );
}

class QueueTransport extends ConsumerWidget {
  const QueueTransport({super.key, required this.toggle});
  final Widget toggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queue = ref.watch(musicQueueProvider);
    final controller = ref.read(playbackControllerProvider.notifier);
    final l = AppLocalizations.of(context)!;
    final previous = IconButton(
      tooltip: l.queuePrevious,
      style: _transportButtonStyle,
      icon: const Icon(AppIcons.previous),
      onPressed: queue.previous.isEmpty ? null : controller.previousTrack,
    );
    final next = IconButton(
      tooltip: l.queueNext,
      style: _transportButtonStyle,
      icon: const Icon(AppIcons.next),
      onPressed: queue.upcoming.isEmpty && queue.repeat != QueueRepeat.all
          ? null
          : () => controller.nextTrack(),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep the play button centered even when the queue buttons need
        // their own line in an unusually narrow window.
        if (constraints.maxWidth < 256) {
          return Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [previous, toggle, next],
              ),
              const Wrap(
                alignment: WrapAlignment.center,
                children: [_QueueShuffleButton(), _QueueRepeatButton()],
              ),
            ],
          );
        }
        return Row(
          key: const Key('now-playing-transport'),
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            const _QueueShuffleButton(),
            previous,
            toggle,
            next,
            const _QueueRepeatButton(),
          ],
        );
      },
    );
  }
}

final _transportButtonStyle = IconButton.styleFrom(
  minimumSize: const Size.square(48),
  fixedSize: const Size.square(48),
  visualDensity: VisualDensity.standard,
);

class _QueueShuffleButton extends ConsumerWidget {
  const _QueueShuffleButton();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canShuffle = ref.watch(
      musicQueueProvider.select((queue) => queue.upcoming.length >= 2),
    );
    return IconButton(
      tooltip: AppLocalizations.of(context)!.queueShuffle,
      style: _transportButtonStyle,
      icon: const Icon(AppIcons.shuffle),
      onPressed: canShuffle
          ? ref.read(musicQueueProvider.notifier).shuffleUpcoming
          : null,
    );
  }
}

class _QueueRepeatButton extends ConsumerWidget {
  const _QueueRepeatButton();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repeat = ref.watch(
      musicQueueProvider.select((queue) => queue.repeat),
    );
    final l = AppLocalizations.of(context)!;
    final label = switch (repeat) {
      QueueRepeat.off => l.queueRepeatOff,
      QueueRepeat.all => l.queueRepeatAll,
      QueueRepeat.one => l.queueRepeatOne,
    };
    return IconButton(
      tooltip: label,
      style: _transportButtonStyle,
      icon: Icon(
        repeat == QueueRepeat.one ? AppIcons.repeatOnce : AppIcons.repeat,
        color: repeat == QueueRepeat.off
            ? null
            : Theme.of(context).colorScheme.primary,
      ),
      onPressed: () => ref
          .read(musicQueueProvider.notifier)
          .setRepeat(
            QueueRepeat.values[(repeat.index + 1) % QueueRepeat.values.length],
          ),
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
                    const _QueueShuffleButton(),
                    const _QueueRepeatButton(),
                  ],
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l.queuePossibleFallback),
                  subtitle: Text(l.queuePossibleFallbackDescription),
                  value: fallback.value ?? false,
                  onChanged: fallback.isLoading
                      ? null
                      : (enabled) async {
                          try {
                            await ref
                                .read(possibleQueueFallbackProvider.notifier)
                                .setEnabled(enabled);
                          } catch (_) {
                            if (context.mounted) {
                              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                                SnackBar(content: Text(l.libraryWriteFailed)),
                              );
                            }
                          }
                        },
                ),
                if (q.autoplay && !q.autoplaySuppressed)
                  Text(l.queueRelatedContinuation, style: theme.textTheme.titleSmall),
                if (q.mayRecommend)
                  Text(switch (q.recommendationStatus) {
                    QueueRecommendationStatus.loading =>
                      l.queueRecommendationLoading,
                    QueueRecommendationStatus.unavailable =>
                      l.queueRecommendationUnavailable,
                    QueueRecommendationStatus.empty =>
                      l.queueRecommendationEmpty,
                    QueueRecommendationStatus.limited =>
                      l.queueRecommendationLimited,
                    _ => '',
                  }, style: theme.textTheme.bodySmall),
                if (q.mayRecommend &&
                    q.recommendationStatus ==
                        QueueRecommendationStatus.unavailable)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      onPressed: controller.retryRecommendations,
                      child: Text(l.retry),
                    ),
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
                      if (entry.recommended)
                        switch (item.source['recommendation_evidence']) {
                          'localLibraryHistory' => l.queueRecommendationLocal,
                          'recordingAssociation' =>
                            l.queueRecommendationRecording,
                          'artistRadio' ||
                          'sharedArtist' ||
                          'artistCatalog' => l.queueRecommendationArtist,
                          'genreRadio' => l.queueRecommendationGenre,
                          _ => l.queueRecommended,
                        },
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
