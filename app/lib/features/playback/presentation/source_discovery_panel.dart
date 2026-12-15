import 'package:flutter/material.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'playback_controls.dart';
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
    required this.playback, required this.controller, this.compact = false, this.onOpen,
    this.allowStart = false, this.sourceOrder = const []});
  final PlaybackDiscoveryView discovery;
  final PlaybackView playback;
  final PlaybackController controller;
  final bool compact, allowStart;
  final List<String> sourceOrder;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(providerPolicyControllerProvider);
    final item = discovery.item;
    if (item == null) return const SizedBox.shrink();
    final l = AppLocalizations.of(context)!;
    final request = playback.request;
    final matches = discovery.matches(request);
    final possiblePlayback = request != null && request.possible &&
        item.links[request.source.provider] == request.source.url;
    final verified = (matches || allowStart) && !possiblePlayback
        ? verifiedPlaybackSources(item, policy) : const <PlaybackSource>[];
    // A committed direct source remains visible even if the item's metadata
    // carries a possible-match status. This proves only that exact source.
    final eligible = playback.phase == PlaybackPhase.active &&
            matches && request != null &&
            canPlaySource(request.source.provider, request.source.url, policy.enabled) &&
            !verified.any((source) => source.provider == request.source.provider)
        ? [...verified, request.source]
        : verified;
    final ordered = sourceOrder.isEmpty ? eligible : [
      for (final provider in sourceOrder)
        ...eligible.where((s) => s.provider == provider),
    ];
    final candidates = discovery.possibleSources.where((s) => policy.enabled.contains(s.provider)).toList();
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
        if (eligible.isNotEmpty) SectionHeading(title: l.verifiedRecordingSources),
        for (final source in ordered)
          Builder(key: ValueKey(('source-option', source.provider, source.url)), builder: (context) {
            final provider = source.provider;
            final active = matches && request?.source.provider == provider &&
                request?.source.url == source.url;
            final pending = matches && playback.pendingSource?.provider == provider;
            final rejected = matches && playback.rejectedSource?.provider == provider;
            final availability = pending ? SourceAvailability.checking :
                rejected && !active ? SourceAvailability.unavailable :
                discovery.availability(provider, playback);
            final label = switch (availability) {
              SourceAvailability.metadataOnly => l.sourceMetadataOnly,
              SourceAvailability.unknown => l.sourceAvailabilityUnknown,
              SourceAvailability.checking => l.sourceAvailabilityChecking,
              SourceAvailability.active => l.sourceAvailabilityActive,
              SourceAvailability.unavailable => l.sourceAvailabilityUnavailable,
            };
            return ListTile(
              key: ValueKey(('playable-source', provider, source.url)),
              leading: ProviderMark(provider: provider),
              title: Text(providerNames[provider] ?? provider),
              subtitle: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label),
                if (active && playback.quality != null)
                  Text(playbackQualityLabel(context, playback.quality!)),
                if (rejected && !active) Text(l.sourceSwitchFailed),
              ]),
              selected: active && playback.phase == PlaybackPhase.active && playback.snapshot.ready,
              onTap: (!active || playback.phase == PlaybackPhase.failed) && !pending &&
                  (canSelect || allowStart && !matches)
                  ? () => controller.playVerifiedSource(item, provider, source.url) : null,
              trailing: active && playback.phase == PlaybackPhase.active && playback.snapshot.ready
                  ? const Icon(AppIcons.checkCircle)
                  : pending ? const Icon(AppIcons.hourglassHigh)
                  : const Icon(AppIcons.play),
            );
          }),
        if (request != null && request.possible && possiblePlayback)
          Text(playbackProvider(context, request)),
        if (eligible.isEmpty && !discovery.running && !possiblePlayback)
          Text(l.noVerifiedPlayableOptions, style: Theme.of(context).textTheme.bodySmall),
        if (candidates.isNotEmpty) SectionHeading(title: l.possibleSources),
        for (final candidate in candidates)
          ListTile(
            key: ValueKey(('picker-candidate', candidate.provider, candidate.id)),
            leading: Artwork(
              access: ref.watch(artworkAccessProvider),
              item: MusicItem(kind: MusicKind.track, name: candidate.title,
                artists: candidate.artists, links: {candidate.provider: candidate.url},
                source: {'artwork': {candidate.provider: candidate.artwork}, 'candidate': true}),
              variants: candidate.artwork, size: 48, presentation: ArtworkContext.detail,
            ),
            title: Text(candidate.title),
            subtitle: Text([providerNames[candidate.provider] ?? candidate.provider,
                ...candidate.artists,
                if (candidate.durationMs case final int ms when ms > 0)
                  playbackTime(Duration(milliseconds: ms)),
                l.unverifiedCandidate].join(' · ')),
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
