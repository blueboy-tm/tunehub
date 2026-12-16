import 'package:flutter/material.dart';
import 'package:tunehub_app/features/playback/domain/playback_backend.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/application/playback_selection.dart';
import 'package:tunehub_app/features/playback/application/playback_discovery.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/features/library/application/library_editor.dart';
import 'package:tunehub_app/features/library/presentation/personal_artwork.dart';
import 'package:tunehub_app/shared/widgets/item_actions.dart';
import 'package:tunehub_app/shared/widgets/context_actions.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/shared/widgets/brand_assets.dart';
import 'package:tunehub_app/shared/theme/brand.dart';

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
              'ok' || 'resolved' => AppIcons.checkCircle,
              'pending' => AppIcons.dotsThree,
              'disabled' => AppIcons.minusCircle,
              _ => AppIcons.info,
            };
            final l10n = AppLocalizations.of(context)!;
            final statusLabel = switch (status) {
              'ok' => l10n.providerStatusOk,
              'resolved' => l10n.providerStatusResolved,
              'pending' => l10n.providerStatusPending,
              'disabled' => l10n.providerStatusDisabled,
              'partial' => l10n.providerStatusPartial,
              'error' => l10n.providerStatusError,
              'unsupported' => l10n.providerStatusUnsupported,
              'not_requested' => l10n.providerStatusNotRequested,
              'not_found' => l10n.providerStatusNotFound,
              'unresolved' => l10n.providerStatusUnresolved,
              'shared_resource' => l10n.providerStatusSharedResource,
              'no_anchor' => l10n.providerStatusNoAnchor,
              'matched' => l10n.providerStatusMatched,
              _ => l10n.providerStatusUnknown,
            };
            final theme = Theme.of(context);
            final statusColors = theme.extension<BrandStatusColors>();
            final statusColor = switch (status) {
              'ok' || 'resolved' => statusColors?.success,
              'partial' || 'error' => statusColors?.warning,
              _ => theme.colorScheme.onSurfaceVariant,
            };
            final label = l10n.providerStatusLabel(providerNames[provider] ?? provider, statusLabel);
            return Tooltip(
              message: label,
              excludeFromSemantics: true,
              child: Semantics(
                label: label,
                excludeSemantics: true,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ProviderMark(provider: provider, muted: status == 'disabled'),
                    const SizedBox(width: BrandSpace.xs),
                    Text(providerNames[provider] ?? provider, style: theme.textTheme.labelSmall),
                    const SizedBox(width: BrandSpace.xs),
                    Icon(icon, size: 16, color: statusColor),
                  ],
                ),
              ),
            );
          },
        ),
    ],
    );
  }
}

class ItemTile extends ConsumerStatefulWidget {
  final MusicItem item;
  final int? position;
  final bool compact;
  final List<MusicItem>? playbackContext;
  final int? playbackIndex;
  final String? playbackLabel;
  const ItemTile({
    super.key,
    required this.item,
    this.position,
    this.compact = false,
    this.playbackContext,
    this.playbackIndex,
    this.playbackLabel,
  });

  @override
  ConsumerState<ItemTile> createState() => _ItemTileState();
}

class _ItemTileState extends ConsumerState<ItemTile> {
  final _menuKey = GlobalKey<ContextActionsButtonState>();

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final position = widget.position;
    final l = AppLocalizations.of(context)!;
    final selection = ref.watch(providerPolicyControllerProvider);
    final access = ref.watch(artworkAccessProvider);
    final playable = selectPlaybackSource(item, selection) != null ||
      (canDiscoverPlayback(item, selection) && ref.watch(playbackDiscoveryEntryProvider) != null);
    final (current, playing) = widget.compact && item.kind == MusicKind.track
        ? ref.watch(playbackControllerProvider.select((view) {
            final source = view.request?.source;
            final same = source != null && selection.enabled.contains(source.provider) &&
                item.links[source.provider] == source.url &&
                view.phase != PlaybackPhase.failed && view.phase != PlaybackPhase.idle;
            return (same, same && view.snapshot.playing);
          }))
        : (false, false);
    final image = selectArtwork(
      item,
      selection.priority,
      selection.enabled,
      artworkSourceTarget(44, MediaQuery.devicePixelRatioOf(context),
          ArtworkContext.thumbnail),
      ArtworkContext.thumbnail,
    ).firstOrNull;
    final hasCover = ref.watch(personalCoverProvider((item, null))) != null;
    void play() {
      final controller = ref.read(playbackControllerProvider.notifier);
      final items = widget.playbackContext, index = widget.playbackIndex;
      if (items != null && index != null) { controller.playCollection(items, index, context: widget.playbackLabel); }
      else { controller.playTrack(item); }
    }
    final actions = ItemActions(item: item, menuKey: _menuKey, onPlay: play);
    final subtitle = [
      if (current) playing ? l.playingThisTrack : l.currentTrack,
      if (item.kind == MusicKind.track && !playable) l.noPlayableSource,
      if (item.source['candidate'] == true) l.unverifiedCandidate,
      if (item.source['credit_role'] == 'featured') l.featuredArtist,
      if (item.artists.isNotEmpty) item.artists.join(', '),
    ].join('\n');
    final providers = selection.priority.where(item.links.containsKey).toList();
    return GestureDetector(
      onSecondaryTap: () => _menuKey.currentState?.open(),
      child: ListTile(
      selected: current,
      shape: widget.compact ? RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(BrandRadius.card)) : null,
      selectedTileColor: Theme.of(context).colorScheme.primary.withValues(alpha: .08),
      leading: position == null || image != null || hasCover
          ? PersonalArtwork(access: access, item: item, size: 44)
          : SizedBox(
              width: 32,
              child: Text(MaterialLocalizations.of(context).formatDecimal(position), textAlign: TextAlign.center),
            ),
      title: Text(
        position != null && (image != null || hasCover)
            ? AppLocalizations.of(context)!.numberedTrack(position, item.name)
            : item.name,
      ),
      subtitle: subtitle.isEmpty && providers.isEmpty ? null : Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (subtitle.isNotEmpty)
            Text(subtitle, maxLines: widget.compact ? 3 : null,
                overflow: widget.compact ? TextOverflow.ellipsis : null),
          if (providers.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: subtitle.isEmpty ? 0 : BrandSpace.xs),
              child: Wrap(
                spacing: BrandSpace.sm,
                runSpacing: BrandSpace.xs,
                children: [
                  for (final provider in providers)
                    Tooltip(
                      message: providerNames[provider] ?? provider,
                      excludeFromSemantics: true,
                      child: ProviderMark(
                        provider: provider,
                        size: 14,
                        muted: !selection.enabled.contains(provider),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
      trailing: widget.compact && playable && MediaQuery.sizeOf(context).width >= 340
          ? Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(
                tooltip: playing ? l.pause : l.playItem(item.name),
                icon: Icon(playing ? AppIcons.pause : AppIcons.play),
                onPressed: () {
                  final controller = ref.read(playbackControllerProvider.notifier);
                  final view = ref.read(playbackControllerProvider);
                  final source = view.request?.source;
                  final policy = ref.read(providerPolicyControllerProvider);
                  final same = source != null && policy.enabled.contains(source.provider) &&
                      item.links[source.provider] == source.url;
                  if (same && view.phase == PlaybackPhase.active) {
                    if (view.snapshot.playing) {
                      controller.pause();
                    } else {
                      controller.play();
                    }
                  } else {
                    play();
                  }
                },
              ),
              actions,
            ])
          : actions,
      onTap: playable ? play : () => showDetail(context, item),
      onLongPress: () => _menuKey.currentState?.open(),
      ),
    );
  }
}
