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
    final request = playback.request;
    final matches = discovery.matches(request);
    final eligible = matches ? verifiedPlaybackSources(item, policy) : const <PlaybackSource>[];
    final canSelect = matches && !playback.switchingQuality &&
        (playback.phase == PlaybackPhase.active || playback.phase == PlaybackPhase.failed);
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
        if (matches && eligible.isNotEmpty) ...[
          SectionHeading(title: l.sourceSelection),
          Wrap(spacing: 8, children: [
            for (final mode in SourceSelectionMode.values)
              ChoiceChip(label: Text(mode == SourceSelectionMode.automatic ? l.sourceAutomatic : l.sourceManual),
                  selected: playback.sourceMode == mode,
                  onSelected: (_) => controller.setSourceMode(mode)),
          ]),
          if (playback.switchingSource || playback.recovering)
            Row(children: [Expanded(child: Text(playback.recovering ? l.sourceRecovering : l.sourceSwitching)),
              TextButton(onPressed: controller.cancelSourceSwitch, child: Text(l.cancel))]),
          if (playback.switchingSource) const CatalogProgress(active: true),
          if (playback.rejectedSource case final PlaybackSource rejected)
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(playback.sourceIssue == SourceSwitchIssue.timelineMismatch
                  ? l.sourceTimelineMismatch : l.sourceSwitchFailed),
              if (canSelect && request?.source.provider != rejected.provider && eligible.any((s) => s.provider == rejected.provider && s.url == rejected.url))
                TextButton(onPressed: () => controller.switchSource(rejected.provider, rejected.url,
                    restart: playback.sourceIssue == SourceSwitchIssue.timelineMismatch),
                    child: Text(playback.sourceIssue == SourceSwitchIssue.timelineMismatch ? l.sourceRestart : l.retry)),
            ]),
        ],
        if (item.links.isNotEmpty) SectionHeading(title: l.detailReferenceSources),
        for (final provider in item.links.keys.where(policy.enabled.contains))
          ListTile(
            dense: true,
            leading: ProviderMark(provider: provider),
            title: Text(providerNames[provider] ?? provider),
            onTap: canSelect && eligible.any((s) => s.provider == provider && (s.provider != request?.source.provider || s.url != request?.source.url))
                ? () => controller.switchSource(provider, item.links[provider]!) : null,
            trailing: matches && request?.source.provider == provider && playback.snapshot.ready && playback.phase == PlaybackPhase.active
                ? const Icon(AppIcons.checkCircle)
                : canSelect && eligible.any((s) => s.provider == provider)
                    ? const Icon(AppIcons.play) : null,
            subtitle: Text(playback.pendingSource?.provider == provider && matches
                ? l.sourceAvailabilityChecking : playback.rejectedSource?.provider == provider && matches
                    ? l.sourceAvailabilityUnavailable : switch (discovery.availability(provider, playback)) {
              SourceAvailability.metadataOnly => l.sourceMetadataOnly,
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
