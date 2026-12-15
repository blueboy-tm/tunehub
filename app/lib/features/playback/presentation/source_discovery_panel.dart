import 'package:flutter/material.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/widgets/brand_assets.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import '../application/playback_controller.dart';
import '../application/playback_discovery.dart';
import '../application/playback_selection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import '../domain/playback_backend.dart';

class SourceDiscoveryPanel extends ConsumerWidget {
  const SourceDiscoveryPanel({super.key, required this.discovery,
    required this.playback, required this.controller, this.compact = false, this.onOpen});
  final PlaybackDiscoveryView discovery;
  final PlaybackView playback;
  final PlaybackController controller;
  final bool compact;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(providerPolicyControllerProvider);
    final item = discovery.item;
    if (item == null) return const SizedBox.shrink();
    final l = AppLocalizations.of(context)!;
    final status = discovery.finding ? l.findingPlaybackSource :
        discovery.exhausted ? l.sourceDiscoveryExhausted :
        discovery.running ? l.discoveringAdditionalSources : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (status != null)
        Row(children: [
          Expanded(child: Semantics(liveRegion: true, child: Text(
              compact || discovery.finding || discovery.exhausted
                  ? '${item.name}\n$status' : status,
              maxLines: compact ? 3 : null, overflow: compact ? TextOverflow.ellipsis : null))),
          if (discovery.exhausted)
            IconButton(tooltip: l.retry, icon: const Icon(AppIcons.arrowClockwise),
                onPressed: controller.retrySourceDiscovery),
          if (discovery.finding || discovery.exhausted)
            IconButton(tooltip: l.cancelSourceDiscovery, icon: const Icon(AppIcons.x),
                onPressed: controller.cancelSourceDiscovery),
          if (compact && onOpen != null)
            IconButton(tooltip: l.openNowPlaying, icon: const Icon(AppIcons.arrowsOutSimple),
                onPressed: onOpen),
        ]),
      if (discovery.running) CatalogProgress(active: true),
      if (!compact) ...[
        if (item.links.isNotEmpty) SectionHeading(title: l.detailReferenceSources),
        for (final provider in item.links.keys.where(policy.enabled.contains))
          ListTile(
            dense: true,
            leading: ProviderMark(provider: provider),
            title: Text(providerNames[provider] ?? provider),
            subtitle: Text(switch (discovery.availability(provider, playback)) {
              SourceAvailability.metadataOnly => l.detailReferenceSources,
              SourceAvailability.unknown => l.sourceAvailabilityUnknown,
              SourceAvailability.checking => l.sourceAvailabilityChecking,
              SourceAvailability.active => l.sourceAvailabilityActive,
              SourceAvailability.unavailable => l.sourceAvailabilityUnavailable,
            }),
          ),
        if (discovery.possibleSources.isNotEmpty) SectionHeading(title: l.possibleSources),
        for (final candidate in discovery.possibleSources.where((candidate) => policy.enabled.contains(candidate.provider)))
          ListTile(
            leading: ProviderMark(provider: candidate.provider),
            title: Text(candidate.title),
            subtitle: Text([providerNames[candidate.provider] ?? candidate.provider,
                ...candidate.artists, l.unverifiedCandidate].join(' · ')),
            trailing: IconButton(tooltip: l.playItem(candidate.title),
                icon: const Icon(AppIcons.play), onPressed: canPlaySource(candidate.provider, candidate.url, policy.enabled)
                  ? () => controller.playPossible(
                  provider: candidate.provider, id: candidate.id, url: candidate.url,
                  title: candidate.title, artists: candidate.artists, artwork: candidate.artwork) : null),
          ),
      ],
    ]);
  }
}
